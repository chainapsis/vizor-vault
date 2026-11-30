//! Exact online test adapter for the native schema-3 payment review JSON contract.

use anyhow::{Result, ensure};
use serde_json::{Value, json};
use vault_core::{
    ReviewNetwork,
    spend_v2::{
        ActionCountV2, AddressKindV2, InputAuthorizationV2, OpaqueZeroOutputCountV2, OutputRoleV2,
        PoolBalanceV2, ReceiverKindV2, ReviewPoolV2, SignatureLocationV2, SpendMemoKindV2,
        SpendReviewV2, SpendScopeV2,
    },
};

const MAX_REVIEW_JSON_BYTES: usize = 128 * 1024;

pub(crate) fn encode(review: &SpendReviewV2, review_hash: &[u8; 32]) -> Result<Vec<u8>> {
    ensure!(
        matches!(review.scope, SpendScopeV2::Single),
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
    let value = json!({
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
            "review_cbor_bytes": review.resource_usage.review_cbor_bytes,
        },
    });
    let bytes = serde_json::to_vec(&value)?;
    ensure!(
        !bytes.is_empty() && bytes.len() <= MAX_REVIEW_JSON_BYTES,
        "schema-2 review exceeds platform bound"
    );
    Ok(bytes)
}

fn pool(value: ReviewPoolV2) -> &'static str {
    match value {
        ReviewPoolV2::Transparent => "transparent",
        ReviewPoolV2::Sapling => "sapling",
        ReviewPoolV2::Orchard => "orchard",
        ReviewPoolV2::Ironwood => "ironwood",
    }
}

fn authorization(value: InputAuthorizationV2) -> &'static str {
    match value {
        InputAuthorizationV2::Required => "required",
        InputAuthorizationV2::PreauthorizedDummy => "preauthorized_dummy",
    }
}

fn output_role(value: OutputRoleV2) -> &'static str {
    match value {
        OutputRoleV2::ExternalPayment => "external_payment",
        OutputRoleV2::OwnedExternalPayment => "owned_external_payment",
        OutputRoleV2::OwnedInternal => "owned_internal",
    }
}

fn address_kind(value: AddressKindV2) -> &'static str {
    match value {
        AddressKindV2::Unified => "unified",
        AddressKindV2::Sapling => "sapling",
        AddressKindV2::Transparent => "transparent",
        AddressKindV2::Tex => "tex",
    }
}

fn receiver_kind(value: ReceiverKindV2) -> &'static str {
    match value {
        ReceiverKindV2::Transparent => "transparent",
        ReceiverKindV2::Sapling => "sapling",
        ReceiverKindV2::Orchard => "orchard",
    }
}

fn memo_kind(value: SpendMemoKindV2) -> &'static str {
    match value {
        SpendMemoKindV2::None => "none",
        SpendMemoKindV2::Empty => "empty",
        SpendMemoKindV2::Text => "text",
        SpendMemoKindV2::Arbitrary => "arbitrary",
    }
}

fn signature_json(value: &SignatureLocationV2) -> Value {
    json!({"pool": pool(value.pool), "action_index": value.action_index})
}

fn balance_json(value: &PoolBalanceV2) -> Value {
    json!({
        "pool": pool(value.pool),
        "input_zat": value.input_zat,
        "output_zat": value.output_zat,
        "net_zat": value.net_zat,
    })
}

fn action_json(value: &ActionCountV2) -> Value {
    json!({"pool": pool(value.pool), "actions": value.actions})
}

fn opaque_zero_output_json(value: &OpaqueZeroOutputCountV2) -> Value {
    json!({"pool": pool(value.pool), "count": value.count})
}
