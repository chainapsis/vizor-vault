//! Exact online test adapter for the native schema-2 review JSON contract.

use std::{fs, path::Path};

use anyhow::{Context, Result, ensure};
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

/// Projects saved, previously native-derived public review facts into the new
/// presentation DTO. This does not revalidate PCZTs or migrate production data.
/// Core fixtures keep their original files; their native DTO gets a sibling.
pub fn write_fee_warning_projections(source: &Path, destination: &Path) -> Result<()> {
    ensure!(!destination.exists(), "destination already exists");
    fs::create_dir_all(destination)?;
    let snapshots = [
        ("app/test/fixtures/spend_v2_review.json", None),
        ("app/test/fixtures/signing_round_schema2_review.json", None),
        (
            "app/test/fixtures/signing_round_owned_transparent_review.json",
            None,
        ),
        (
            "app/test/fixtures/signing_round_one_time_mixed_review.json",
            None,
        ),
        (
            "app/test/fixtures/output-roles/plain-t-mainnet.native-review.json",
            None,
        ),
        (
            "app/test/fixtures/output-roles/self-mainnet.native-review.json",
            None,
        ),
        (
            "app/test/fixtures/output-roles/orchard-to-ironwood-mainnet.native-review.json",
            None,
        ),
        (
            "app/android/app/src/test/resources/round-review-schema2.json",
            None,
        ),
        ("app/ios/RunnerTests/round-review-schema2.json", None),
        ("app/ios/RunnerTests/one-time-mixed-round-review.json", None),
        (
            "crates/vault-mobile/test-fixtures/spend-v2-review.json",
            None,
        ),
        (
            "crates/vault-test-host/test-fixtures/native-spend-v2-review.json",
            None,
        ),
        (
            "fixtures/native-vault/review.json",
            Some("fixtures/native-vault/native-review.json"),
        ),
        (
            "fixtures/ordinary-send/review.json",
            Some("fixtures/ordinary-send/native-review.json"),
        ),
        (
            "crates/vault-mobile/test-fixtures/multiple-recipient-native-vault/review.json",
            Some(
                "crates/vault-mobile/test-fixtures/multiple-recipient-native-vault/native-review.json",
            ),
        ),
        (
            "crates/vault-mobile/test-fixtures/independent-batch-native-vault/review.json",
            Some(
                "crates/vault-mobile/test-fixtures/independent-batch-native-vault/native-review.json",
            ),
        ),
    ];
    let mut exported = Vec::new();
    let mut skipped = Vec::new();
    for (relative_source, relative_target) in snapshots {
        let target = relative_target.unwrap_or(relative_source);
        let bytes = fs::read(source.join(relative_source)).with_context(|| relative_source)?;
        let original: Value = serde_json::from_slice(&bytes)?;
        let mut projection = original.clone();
        if let Err(error) = project_saved_fee_warning(&mut projection) {
            skipped.push(json!({"source": relative_source, "reason": error.to_string()}));
            continue;
        }
        let mut stripped = projection.clone();
        strip_fee_warning(&mut stripped);
        let mut original_facts = original.clone();
        strip_fee_warning(&mut original_facts);
        ensure!(
            stripped == original_facts,
            "original facts changed: {relative_source}"
        );
        let projected = if bytes.iter().filter(|byte| **byte == b'\n').count() <= 1 {
            serde_json::to_vec(&projection)?
        } else {
            serde_json::to_vec_pretty(&projection)?
        };
        for (directory, relative, content) in [
            ("original", relative_source, bytes.as_slice()),
            ("projected", target, projected.as_slice()),
        ] {
            let path = destination.join(directory).join(relative);
            fs::create_dir_all(path.parent().context("snapshot parent")?)?;
            fs::write(path, content)?;
        }
        exported.push(json!({
            "source": relative_source,
            "target": target,
            "source_sha256": hex::encode(crate::fixture::sha256(&bytes)),
            "projection_sha256": hex::encode(crate::fixture::sha256(&projected)),
            "all_original_values_and_array_order_preserved": true,
        }));
    }
    fs::write(
        destination.join("provenance.json"),
        serde_json::to_vec_pretty(&json!({
            "schema": "vault.fee-warning-fixture-projection.v1",
            "exporter": "vault-test-host::schema2_review::write_fee_warning_projections",
            "predicate": "vault_core::spend_v2::fee_above_zip317_rev0",
            "evidence_scope": "presentation DTO alignment only; no new native PCZT validation claim",
            "core_preimages_changed": false,
            "files": exported,
            "skipped": skipped,
        }))?,
    )?;
    Ok(())
}

fn project_saved_fee_warning(value: &mut Value) -> Result<bool> {
    use vault_core::spend_v2::{fee_above_zip317_rev0, zip317_rev0_fee};

    let object = value.as_object_mut().context("review object")?;
    let warning = if let Some(content) = object.get_mut("content") {
        let content = content.as_object_mut().context("payment content")?;
        let members = content
            .get_mut("members")
            .and_then(Value::as_array_mut)
            .context("payment members")?;
        ensure!(!members.is_empty(), "empty payment members");
        let warnings = members
            .iter_mut()
            .map(|member| {
                let warning =
                    project_saved_fee_warning(member.get_mut("review").context("member review")?)?;
                let member = member.as_object_mut().context("member envelope")?;
                member
                    .entry("change_index_unusual")
                    .or_insert(Value::Bool(false));
                Ok(warning)
            })
            .collect::<Result<Vec<_>>>()?;
        let warning = warnings.into_iter().any(|warning| warning);
        if let Some(existing) = content.get("fee_above_standard") {
            ensure!(
                existing.as_bool() == Some(warning),
                "inconsistent existing round fee warning"
            );
        }
        content.insert("fee_above_standard".into(), warning.into());
        content
            .entry("change_index_unusual")
            .or_insert(Value::Bool(false));
        return Ok(warning);
    } else if let Some(items) = object.get_mut("items") {
        let items = items.as_array_mut().context("independent items")?;
        ensure!(!items.is_empty(), "empty independent items");
        let warnings = items
            .iter_mut()
            .map(|item| project_saved_fee_warning(item.get_mut("review").context("item review")?))
            .collect::<Result<Vec<_>>>()?;
        warnings.into_iter().any(|warning| warning)
    } else {
        let fee = object
            .get("fee_zat")
            .and_then(Value::as_u64)
            .context("verified fee")?;
        let actions = if let Some(resource) = object.get("resource_usage") {
            resource
                .get("total_actions")
                .and_then(Value::as_u64)
                .context("verified total actions")?
        } else {
            object
                .get("action_count")
                .and_then(Value::as_u64)
                .context("verified action count")?
        };
        let actions = u32::try_from(actions).context("action count exceeds verified bound")?;
        if let Some(conventional) = object.get("conventional_fee_zat") {
            ensure!(
                conventional.as_u64() == Some(zip317_rev0_fee(actions)),
                "inconsistent Rev0 baseline"
            );
        }
        fee_above_zip317_rev0(fee, actions)
    };
    if let Some(existing) = object.get("fee_above_standard") {
        ensure!(
            existing.as_bool() == Some(warning),
            "inconsistent existing fee warning"
        );
    }
    object.insert("fee_above_standard".into(), warning.into());
    // Z-3/Z-4 belong to the strict SpendReviewV2 contract. Older
    // transaction-review DTOs have no schema version and must not acquire
    // fields that their consumers do not define.
    if object.contains_key("schema_version") {
        object
            .entry("opaque_zero_outputs")
            .or_insert_with(|| Value::Array(Vec::new()));
        object
            .entry("change_index_unusual")
            .or_insert(Value::Bool(false));
    }
    Ok(warning)
}

fn strip_fee_warning(value: &mut Value) {
    match value {
        Value::Object(object) => {
            object.remove("fee_above_standard");
            object.remove("opaque_zero_outputs");
            object.remove("change_index_unusual");
            object.values_mut().for_each(strip_fee_warning);
        }
        Value::Array(values) => values.iter_mut().for_each(strip_fee_warning),
        _ => {}
    }
}

#[cfg(test)]
mod fee_projection_tests {
    use super::*;

    #[test]
    fn saved_dto_projection_uses_the_core_predicate_and_preserves_every_original_fact() {
        let original = json!({"items": [
            {"review": {"fee_zat": 15_000, "action_count": 2, "review_hash": "unchanged"}},
            {"review": {"fee_zat": 0, "action_count": 2, "review_hash": "also unchanged"}},
        ], "total_fee_zat": 15_000});
        let mut projection = original.clone();
        assert!(project_saved_fee_warning(&mut projection).unwrap());
        assert_eq!(
            projection["items"][1]["review"]["fee_above_standard"],
            false
        );
        assert!(
            projection["items"][0]["review"]
                .get("opaque_zero_outputs")
                .is_none()
        );
        assert!(
            projection["items"][0]["review"]
                .get("change_index_unusual")
                .is_none()
        );
        strip_fee_warning(&mut projection);
        assert_eq!(projection, original);

        let mut strict = json!({
            "schema_version": 2,
            "fee_zat": 15_000,
            "action_count": 2,
        });
        assert!(project_saved_fee_warning(&mut strict).unwrap());
        assert_eq!(strict["opaque_zero_outputs"], json!([]));
        assert_eq!(strict["change_index_unusual"], false);
    }

    #[test]
    fn saved_dto_projection_never_guesses_missing_or_malformed_facts() {
        for mut value in [
            json!({"fee_zat": 1000}),
            json!({"fee_zat": "1000", "action_count": 2}),
            json!({"fee_zat": 1000, "action_count": 2, "conventional_fee_zat": 1000}),
        ] {
            assert!(project_saved_fee_warning(&mut value).is_err());
        }
    }
}
