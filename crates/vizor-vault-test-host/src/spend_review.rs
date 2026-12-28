//! Exact online test adapter for the native schema-1 payment review JSON contract.

use anyhow::{Result, ensure};
use serde_json::{Value, json};
use vizor_vault_core::{
    ReviewNetwork,
    spend::{
        ActionCount, AddressKind, InputAuthorization, OpaqueZeroOutputCount, OutputRole,
        PoolBalance, ReceiverKind, ReviewPool, SignatureLocation, SpendMemoKind, SpendReview,
        SpendScope,
    },
    transparent_inputs::TransparentInputScope,
};

const MAX_REVIEW_JSON_BYTES: usize = vizor_vault_protocol::signing_limits::MEMBER_JSON_BYTES;

pub(crate) fn encode(review: &SpendReview, review_hash: &[u8; 32]) -> Result<Vec<u8>> {
    ensure!(
        matches!(review.scope, SpendScope::Single),
        "native corpus UI fixture only accepts single spends"
    );
    let inputs = review
        .inputs
        .iter()
        .map(|value| {
            json!({
                "pool": pool(value.pool),
                "action_index": value.action_index,
                "value_zat": value.value_zat,
                "nullifier": hex::encode(value.nullifier),
                "randomized_key": hex::encode(value.randomized_key),
                "authorization": authorization(value.authorization),
                "address_source": value.address_source.as_str(),
            })
        })
        .collect::<Vec<_>>();
    let outputs = review
        .outputs
        .iter()
        .map(|value| {
            json!({
                "pool": pool(value.pool),
                "action_index": value.action_index,
                "role": output_role(value.role),
                "address_kind": address_kind(value.address_kind),
                "receiver_kind": receiver_kind(value.receiver_kind),
                "address": value.address,
                "receiver_hex": hex::encode(&value.receiver),
                "amount_zat": value.amount_zat,
                "memo_hex": value.memo.as_ref().map(hex::encode),
                "memo_kind": memo_kind(value.memo_kind),
            })
        })
        .collect::<Vec<_>>();
    let mut value = json!({
        "schema_version": review.schema_version,
        "request_id": hex::encode(review.request_id),
        "request_digest": hex::encode(review.request_digest),
        "review_hash": hex::encode(review_hash),
        "network": match review.network { ReviewNetwork::Mainnet => "mainnet", ReviewNetwork::Testnet => "testnet" },
        "account_commitment": hex::encode(review.account_commitment),
        "transaction_version": review.transaction_version,
        "consensus_branch_id": review.consensus_branch_id,
        "expiry_height": review.expiry_height,
        "scope": {"kind": "single"},
        "effect_hash": hex::encode(review.effect_hash),
        "shielded_sighash": hex::encode(review.shielded_sighash),
        "inputs": inputs,
        "outputs": outputs,
        "opaque_zero_outputs": review.opaque_zero_outputs.iter().map(opaque_zero_output_json).collect::<Vec<_>>(),
        "pool_balances": review.pool_balances.iter().map(balance_json).collect::<Vec<_>>(),
        "fee_zat": review.fee_zat,
        "conventional_fee_zat": review.conventional_fee_zat,
        "fee_overpay_zat": review.fee_overpay_zat,
        "fee_above_standard": review.fee_above_standard(),
        "change_index_unusual": review.change_index_unusual,
        "external_payment_zat": review.external_payment_zat,
        "external_debit_zat": review.external_debit_zat,
        "required_signatures": review.required_signatures.iter().map(signature_json).collect::<Vec<_>>(),
        "action_counts": review.action_counts.iter().map(action_json).collect::<Vec<_>>(),
        "resource_usage": {
            "signer_pczt_bytes": review.resource_usage.signer_pczt_bytes,
            "total_actions": review.resource_usage.total_actions,
            "required_signatures": review.resource_usage.required_signatures,
            "review_protobuf_bytes": review.resource_usage.review_protobuf_bytes,
        },
    });
    value["quantum_safe_inputs"] = Value::Array(
        review
            .quantum_safe_inputs
            .iter()
            .map(|i| {
                json!({
                    "receiver_kind": receiver_kind(i.receiver_kind), "action_index": i.action_index,
                    "prevout_txid": hex::encode(i.prevout_txid), "prevout_index": i.prevout_index,
                    "value_zat": i.value_zat, "commitment": hex::encode(i.commitment),
                    "key_index": i.key_index, "digest": hex::encode(i.digest)
                })
            })
            .collect(),
    );
    value["transparent_inputs"] = Value::Array(review.transparent_inputs.iter().map(|i| json!({
        "action_index": i.action_index, "prevout_txid": hex::encode(i.prevout_txid),
        "prevout_index": i.prevout_index, "value_zat": i.value_zat, "pubkey": hex::encode(i.pubkey),
        "scope": match i.scope {TransparentInputScope::External=>"external",TransparentInputScope::Internal=>"internal",TransparentInputScope::Ephemeral=>"ephemeral"},
        "child_index": i.child_index, "sighash_type": i.sighash_type, "sighash": hex::encode(i.sighash)
    })).collect());
    let bytes = serde_json::to_vec(&value)?;
    ensure!(
        !bytes.is_empty() && bytes.len() <= MAX_REVIEW_JSON_BYTES,
        "schema-1 payment review exceeds platform bound"
    );
    Ok(bytes)
}

fn pool(value: ReviewPool) -> &'static str {
    match value {
        ReviewPool::Transparent => "transparent",
        ReviewPool::Sapling => "sapling",
        ReviewPool::Orchard => "orchard",
        ReviewPool::Ironwood => "ironwood",
        ReviewPool::QuantumSafe => "quantum_safe",
    }
}

fn authorization(value: InputAuthorization) -> &'static str {
    match value {
        InputAuthorization::Required => "required",
        InputAuthorization::PreauthorizedDummy => "preauthorized_dummy",
    }
}

fn output_role(value: OutputRole) -> &'static str {
    match value {
        OutputRole::ExternalPayment => "external_payment",
        OutputRole::OwnedExternalPayment => "owned_external_payment",
        OutputRole::OwnedInternal => "owned_internal",
        OutputRole::ClaimedOwnPayment => "claimed_own_payment",
    }
}

fn address_kind(value: AddressKind) -> &'static str {
    match value {
        AddressKind::Unified => "unified",
        AddressKind::Sapling => "sapling",
        AddressKind::Transparent => "transparent",
        AddressKind::Tex => "tex",
        AddressKind::QuantumSafe => "quantum_safe",
    }
}

fn receiver_kind(value: ReceiverKind) -> &'static str {
    match value {
        ReceiverKind::Transparent => "transparent",
        ReceiverKind::Sapling => "sapling",
        ReceiverKind::Orchard => "orchard",
        ReceiverKind::QuantumSafe => "quantum_safe",
    }
}

fn memo_kind(value: SpendMemoKind) -> &'static str {
    match value {
        SpendMemoKind::None => "none",
        SpendMemoKind::Empty => "empty",
        SpendMemoKind::Text => "text",
        SpendMemoKind::Arbitrary => "arbitrary",
    }
}

fn signature_json(value: &SignatureLocation) -> Value {
    json!({"pool": pool(value.pool), "action_index": value.action_index})
}

fn balance_json(value: &PoolBalance) -> Value {
    json!({
        "pool": pool(value.pool),
        "input_zat": value.input_zat,
        "output_zat": value.output_zat,
        "net_zat": value.net_zat,
    })
}

fn action_json(value: &ActionCount) -> Value {
    json!({"pool": pool(value.pool), "actions": value.actions})
}

fn opaque_zero_output_json(value: &OpaqueZeroOutputCount) -> Value {
    json!({"pool": pool(value.pool), "count": value.count})
}
