//! Row-specific corruptions enter prepare_hidden -> review_request -> the real
//! serializer/read-back. No native validator or direct strict-validator call.
use super::*;
use serde_json::{Value, json};
use std::{cell::RefCell, rc::Rc};

struct Mutation {
    path: String,
    replacement: Option<Value>,
    expected_changes: Option<Vec<String>>,
}

fn set(path: &str, value: Value) -> Mutation {
    Mutation {
        path: path.into(),
        replacement: Some(value),
        expected_changes: None,
    }
}

fn remove(path: &str) -> Mutation {
    Mutation {
        path: path.into(),
        replacement: None,
        expected_changes: None,
    }
}

fn leaf(path: &str, value: Value) -> Mutation {
    let mut mutation = set(path, value);
    mutation.expected_changes = Some(vec![path.into()]);
    mutation
}

fn changed_paths(before: &Value, after: &Value, path: &str, changes: &mut Vec<String>) {
    match (before, after) {
        (Value::Object(a), Value::Object(b)) => {
            let keys: std::collections::BTreeSet<_> = a.keys().chain(b.keys()).collect();
            for key in keys {
                let child = format!("{path}/{key}");
                match (a.get(key), b.get(key)) {
                    (Some(a), Some(b)) => changed_paths(a, b, &child, changes),
                    _ => changes.push(child),
                }
            }
        }
        (Value::Array(a), Value::Array(b)) if a.len() == b.len() => {
            for (index, (a, b)) in a.iter().zip(b).enumerate() {
                changed_paths(a, b, &format!("{path}/{index}"), changes);
            }
        }
        _ if before != after => changes.push(path.into()),
        _ => {}
    }
}

fn changed(value: &Value) -> Value {
    match value {
        // An absent record, such as a non-TEX review's linked TEX fees.
        Value::Null => json!(0),
        Value::Bool(v) => json!(!v),
        Value::Number(v) => json!(v.as_u64().unwrap().checked_add(1).unwrap()),
        Value::String(v)
            if !v.is_empty()
                && v.len().is_multiple_of(2)
                && v.bytes()
                    .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase()) =>
        {
            // Preserve digest/receiver grammar for semantic identity mutations.
            let first = if v.starts_with('0') { '1' } else { '0' };
            json!(format!("{first}{}", &v[1..]))
        }
        Value::String(v) => json!(format!("{v}x")),
        _ => panic!("scalar mutation"),
    }
}

impl Mutation {
    fn apply(&self, value: &mut Value) {
        let original = value.clone();
        match &self.replacement {
            Some(replacement) => {
                *value.pointer_mut(&self.path).expect("existing row field") = replacement.clone();
            }
            None => {
                let (parent, key) = self.path.rsplit_once('/').unwrap();
                value
                    .pointer_mut(parent)
                    .unwrap()
                    .as_object_mut()
                    .unwrap()
                    .remove(key)
                    .unwrap();
            }
        }
        assert_ne!(*value, original, "mutation must change {}", self.path);
        let mut actual = Vec::new();
        changed_paths(&original, value, "", &mut actual);
        if let Some(expected) = &self.expected_changes {
            assert_eq!(&actual, expected, "exact changed paths");
        } else {
            assert!(
                actual
                    .iter()
                    .all(|p| p == &self.path || p.starts_with(&format!("{}/", self.path)))
            );
        }
    }
}

// Exact field-order counterexamples to Serde's positional struct input. Each
// array keeps every value unchanged; only the required JSON object shape changes.
fn matching_closed_record_sequences(value: &Value) -> Vec<Mutation> {
    const ORDERS: &[&[&str]] = &[
        &["kind"],
        &[
            "pool",
            "action_index",
            "value_zat",
            "nullifier",
            "randomized_key",
            "authorization",
            "address_source",
        ],
        &[
            "pool",
            "action_index",
            "role",
            "address_kind",
            "receiver_kind",
            "address",
            "receiver_hex",
            "amount_zat",
            "memo_hex",
            "memo_kind",
        ],
        &["pool", "count"],
        &["pool", "input_zat", "output_zat", "net_zat"],
        &["pool", "action_index"],
        &["pool", "actions"],
        &[
            "signer_pczt_bytes",
            "total_actions",
            "required_signatures",
            "review_cbor_bytes",
        ],
        &[
            "action_index",
            "prevout_txid",
            "prevout_index",
            "value_zat",
            "pubkey",
            "scope",
            "child_index",
            "sighash_type",
            "sighash",
        ],
        &[
            "schema_version",
            "request_id",
            "request_digest",
            "review_hash",
            "network",
            "account_commitment",
            "transaction_version",
            "consensus_branch_id",
            "expiry_height",
            "scope",
            "effect_hash",
            "shielded_sighash",
            "inputs",
            "quantum_safe_inputs",
            "transparent_inputs",
            "outputs",
            "opaque_zero_outputs",
            "pool_balances",
            "fee_zat",
            "conventional_fee_zat",
            "fee_overpay_zat",
            "fee_above_standard",
            "change_index_unusual",
            "external_payment_zat",
            "external_debit_zat",
            "required_signatures",
            "action_counts",
            "resource_usage",
        ],
        &["ordinal", "change_index_unusual", "review"],
        &[
            "canonical_bytes",
            "fragment_count",
            "max_qr_side",
            "qr_payload_bytes",
        ],
        &[
            "pool",
            "input_zat",
            "owned_output_zat",
            "external_output_zat",
            "net_zat",
        ],
        &["parent_ordinal", "pool", "action_index", "value_zat"],
        &[
            "schema_version",
            "profile",
            "purpose",
            "operation_id",
            "request_digest",
            "network",
            "account_commitment",
            "member_count",
            "review_binding",
            "projected_response_geometry",
            "content",
        ],
        &["action", "headline_zat", "recipient_count"],
        &[
            "presentation",
            "fee_zat",
            "fee_above_standard",
            "change_index_unusual",
            "total_leaving_zat",
            "pools",
            "verified_intermediates",
            "members",
        ],
        &[
            "schema_version",
            "request_id",
            "request_digest",
            "review_hash",
            "network",
            "account_commitment",
            "consensus_branch_id",
            "round_id",
            "round_name",
            "snapshot_height",
            "raw_amount_zat",
            "delegated_amount_zat",
            "ballot_count",
            "hotkey_address",
            "hotkey_receiver",
            "effect_hash",
            "shielded_sighash",
            "context_digest",
            "required_signatures",
        ],
        &["ordinal", "review"],
        &[
            "round_id",
            "round_name",
            "snapshot_height",
            "hotkey_address",
            "hotkey_receiver",
            "raw_amount_zat",
            "delegated_amount_zat",
            "ballot_count",
            "members",
        ],
        &[
            "network",
            "account_commitment",
            "expiry_height",
            "input_kind",
            "input_zat",
            "action",
            "headline_zat",
            "recipient_count",
            "fee_zat",
            "fee_above_standard",
            "change_index_unusual",
            "total_leaving_zat",
            "kept_zat",
            "linked_tex",
            "outputs",
        ],
        &["intermediate_zat", "transfer_fee_zat", "payment_fee_zat"],
        &["kind", "address", "amount_zat", "role", "headline"],
    ];
    fn visit(value: &Value, path: &str, cases: &mut Vec<Mutation>) {
        match value {
            Value::Object(object) => {
                let fields = ORDERS
                    .iter()
                    .find(|fields| {
                        fields.len() == object.len()
                            && fields.iter().all(|key| object.contains_key(*key))
                    })
                    .expect("every closed producer record has a declared field order");
                cases.push(set(
                    path,
                    Value::Array(fields.iter().map(|key| object[*key].clone()).collect()),
                ));
                for (key, child) in object {
                    visit(child, &format!("{path}/{key}"), cases);
                }
            }
            Value::Array(items) => {
                for (index, child) in items.iter().enumerate() {
                    visit(child, &format!("{path}/{index}"), cases);
                }
            }
            _ => {}
        }
    }
    let mut cases = Vec::new();
    visit(value, "", &mut cases);
    let geometry = cases
        .iter()
        .find(|m| m.path == "/projected_response_geometry")
        .unwrap();
    assert_eq!(
        geometry.replacement,
        Some(json!([
            value["projected_response_geometry"]["canonical_bytes"],
            value["projected_response_geometry"]["fragment_count"],
            null,
            null
        ]))
    );
    assert!(cases.len() >= 4);
    cases
}

fn sapling_input_sources(value: &Value) -> Vec<Mutation> {
    let path = "/content/members/0/review/inputs";
    let inputs = value.pointer(path).unwrap().as_array().unwrap();
    let mut cases = Vec::new();
    for (index, input) in inputs.iter().enumerate() {
        if input["pool"] != "sapling" {
            continue;
        }
        assert_eq!(input["authorization"], "required");
        assert_eq!(input["address_source"], "standard");
        for source in ["one_time", "refund"] {
            cases.push(leaf(
                &format!("{path}/{index}/address_source"),
                json!(source),
            ));
        }
    }
    assert_eq!(
        cases.len(),
        4,
        "two mutations for each of two Sapling inputs"
    );
    cases
}

fn matrix(row: u8, voting: bool, value: &Value) -> Vec<Mutation> {
    let c = "/content";
    let m = "/content/members/0";
    let r = "/content/members/0/review";
    let mut cases = Vec::new();
    fn alter(cases: &mut Vec<Mutation>, value: &Value, path: String) {
        cases.push(set(
            &path,
            changed(value.pointer(&path).expect("row scalar")),
        ));
    }
    match row {
        1 => {
            for key in [
                "operation_id",
                "request_digest",
                "account_commitment",
                "member_count",
                "review_binding",
            ] {
                alter(&mut cases, value, format!("/{key}"));
            }
            cases.push(leaf(
                "/network",
                json!(if value["network"] == "mainnet" {
                    "testnet"
                } else {
                    "mainnet"
                }),
            ));
            for key in [
                "manifest_digest",
                "round_index",
                "roundCount",
                "first_ordinal",
                "end_ordinal",
                "final_round",
                "expected_prefix_digest",
                "projected_prefix_digest",
            ] {
                for removed in [Value::Null, json!(0)] {
                    let mut extra = value.clone();
                    extra.as_object_mut().unwrap().insert(key.into(), removed);
                    let mut mutation = set("", extra);
                    mutation.expected_changes = Some(vec![format!("/{key}")]);
                    cases.push(mutation);
                }
            }
        }
        2 => {
            cases.extend(matching_closed_record_sequences(value));
            if !voting {
                let mut null_memos = 0;
                for (member, envelope) in value["content"]["members"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .enumerate()
                {
                    for (output, item) in envelope["review"]["outputs"]
                        .as_array()
                        .unwrap()
                        .iter()
                        .enumerate()
                    {
                        if item["pool"] == "transparent" {
                            assert!(item.as_object().unwrap().contains_key("memo_hex"));
                            assert!(
                                item["memo_hex"].is_null(),
                                "valid transparent memo is present null"
                            );
                            cases.push(remove(&format!(
                                "/content/members/{member}/review/outputs/{output}/memo_hex"
                            )));
                            null_memos += 1;
                        }
                    }
                }
                assert!(
                    null_memos > 0,
                    "row 2 deletes an actual transparent null memo"
                );
            }
            for path in ["", "/projected_response_geometry", c, m, r] {
                for key in value.pointer(path).unwrap().as_object().unwrap().keys() {
                    cases.push(remove(&format!("{path}/{key}")));
                }
                let mut extra = value.pointer(path).unwrap().clone();
                extra
                    .as_object_mut()
                    .unwrap()
                    .insert("unknown".into(), json!(true));
                cases.push(set(path, extra));
            }
            for path in [
                "/purpose".into(),
                format!("{c}/members"),
                format!("{m}/review"),
            ] {
                cases.push(remove(&path));
                for wrong in [Value::Null, json!(true), json!(3), json!("wrong")] {
                    cases.push(set(&path, wrong));
                }
            }
            if !voting {
                for collection in ["inputs", "outputs"] {
                    let path = format!("{r}/{collection}/0");
                    for key in value.pointer(&path).unwrap().as_object().unwrap().keys() {
                        cases.push(remove(&format!("{path}/{key}")));
                    }
                    let mut extra = value.pointer(&path).unwrap().clone();
                    extra
                        .as_object_mut()
                        .unwrap()
                        .insert("unknown".into(), json!(0));
                    cases.push(set(&path, extra));
                    cases.push(set(&path, json!([])));
                }
            }
        }
        3 => {
            let path = format!("{c}/members");
            let members = value.pointer(&path).unwrap().as_array().unwrap();
            assert!(members.len() >= 2, "multi-member control");
            cases.push(set(&path, json!([])));
            cases.push(set(&path, json!(&members[..1])));
            let mut extra = members.clone();
            extra.push(members[0].clone());
            cases.push(set(&path, json!(extra)));
            let mut swapped = members.clone();
            swapped.swap(0, 1);
            cases.push(set(&path, json!(swapped)));
            cases.push(set(&format!("{m}/ordinal"), json!(9)));
            cases.push(set(
                "/content/members/1/ordinal",
                value["content"]["members"][0]["ordinal"].clone(),
            ));
        }
        5 => {
            for schema in [0, 2, 3, 4] {
                cases.push(set(&format!("{r}/schema_version"), json!(schema)));
            }
            for key in ["fee_above_standard", "change_index_unusual"] {
                for wrong in [json!(0), Value::Null, json!("false")] {
                    cases.push(set(&format!("{r}/{key}"), wrong));
                }
                cases.push(remove(&format!("{r}/{key}")));
            }
        }
        6 => {
            cases.push(set(&format!("{r}/network"), json!("unknown")));
            cases.push(set(
                "/content/members/1/review/network",
                json!(
                    if value["content"]["members"][1]["review"]["network"] == "mainnet" {
                        "testnet"
                    } else {
                        "mainnet"
                    }
                ),
            ));
        }
        7 => {
            let inputs = value["content"]["members"][0]["review"]["inputs"]
                .as_array()
                .unwrap();
            if let Some((index, one_time)) = inputs
                .iter()
                .enumerate()
                .find(|(_, i)| i["address_source"] == "one_time")
            {
                assert_eq!(one_time["pool"], "ironwood");
                assert_eq!(one_time["authorization"], "required");
                assert!(one_time["value_zat"].as_u64().unwrap() > 0);
                let path = format!("{r}/inputs/{index}");
                // Hold the valid one-time source fixed while independently
                // breaking its pool and authorization relations.
                cases.push(leaf(&format!("{path}/pool"), json!("orchard")));
                cases.push(leaf(
                    &format!("{path}/authorization"),
                    json!("preauthorized_dummy"),
                ));
                cases.push(leaf(&format!("{path}/address_source"), json!("unknown")));
            } else {
                let (index, standard) = inputs
                    .iter()
                    .enumerate()
                    .find(|(_, i)| {
                        i["pool"] == "orchard"
                            && i["authorization"] == "required"
                            && i["value_zat"].as_u64().unwrap() > 0
                    })
                    .expect("positive required Orchard input");
                assert_eq!(standard["address_source"], "standard");
                let path = format!("{r}/inputs/{index}");
                for (key, wrong) in [
                    ("pool", json!("unknown")),
                    ("address_source", json!("unknown")),
                    ("authorization", json!("unknown")),
                    ("address_source", json!("one_time")),
                ] {
                    cases.push(leaf(&format!("{path}/{key}"), wrong));
                }
                let (index, dummy) = inputs
                    .iter()
                    .enumerate()
                    .find(|(_, i)| {
                        i["pool"] == "ironwood" && i["authorization"] == "preauthorized_dummy"
                    })
                    .expect("preauthorized Ironwood dummy");
                assert_eq!(dummy["value_zat"], 0);
                assert_eq!(dummy["address_source"], "standard");
                let path = format!("{r}/inputs/{index}");
                cases.push(leaf(&format!("{path}/value_zat"), json!(1)));
                cases.push(leaf(&format!("{path}/address_source"), json!("one_time")));
            }
        }
        8 => {
            let path = format!("{r}/opaque_zero_outputs");
            let actual = value.pointer(&path).unwrap().as_array().unwrap();
            assert_eq!(actual.len(), 2, "valid two-pool producer control");
            assert_eq!(actual[0], json!({"pool":"orchard","count":1}));
            assert_eq!(actual[1], json!({"pool":"ironwood","count":1}));
            cases.push(remove(&path));
            cases.push(leaf(&format!("{path}/0/pool"), json!("transparent")));
            for wrong in [json!(0), json!(-1), json!(4294967296u64)] {
                cases.push(leaf(&format!("{path}/0/count"), wrong));
            }
            // Counts and cardinality stay identical; neither a length mismatch
            // nor an unrelated amount can mask order/duplicate rejection.
            cases.push(leaf(&format!("{path}/1/pool"), json!("orchard")));
            let mut reversed = actual.clone();
            reversed.reverse();
            assert_eq!(reversed.len(), actual.len());
            assert_eq!(
                reversed.iter().map(|v| &v["count"]).collect::<Vec<_>>(),
                actual.iter().map(|v| &v["count"]).collect::<Vec<_>>()
            );
            let mut swap = set(&path, json!(reversed));
            swap.expected_changes = Some(vec![format!("{path}/0/pool"), format!("{path}/1/pool")]);
            cases.push(swap);
            cases.push(set(&path, json!(&actual[..1])));
            let mut extra = actual.clone();
            extra.push(actual[1].clone());
            cases.push(set(&path, json!(extra)));
        }
        9 => {
            alter(&mut cases, value, format!("{c}/fee_above_standard"));
            alter(&mut cases, value, format!("{r}/fee_above_standard"));
        }
        10 => {
            for path in [
                format!("{c}/change_index_unusual"),
                format!("{m}/change_index_unusual"),
                format!("{r}/change_index_unusual"),
            ] {
                cases.push(leaf(&path, changed(value.pointer(&path).unwrap())));
            }
            for wrong in [Value::Null, json!(0), json!("true")] {
                cases.push(set(&format!("{m}/change_index_unusual"), wrong));
            }
        }
        11 => {
            for path in [
                format!("{c}/fee_zat"),
                format!("{c}/total_leaving_zat"),
                format!("{r}/fee_zat"),
            ] {
                for wrong in [
                    json!(-1),
                    json!(0.5),
                    json!(true),
                    json!("18446744073709551616"),
                    json!(2_100_000_000_000_001u64),
                ] {
                    cases.push(set(&path, wrong));
                }
            }
            cases.push(set(&format!("{c}/total_leaving_zat"), json!(0)));
        }
        12 => {
            for key in ["input_zat", "owned_output_zat", "external_output_zat"] {
                alter(&mut cases, value, format!("{c}/pools/0/{key}"));
            }
            cases.push(set(&format!("{c}/pools/0/pool"), json!("unknown")));
            for wrong in [
                json!(0),
                json!("+0"),
                json!("-0"),
                json!("00"),
                json!("184467440737095516160000000000000000000000"),
            ] {
                if &wrong != value.pointer("/content/pools/0/net_zat").unwrap() {
                    cases.push(set("/content/pools/0/net_zat", wrong));
                }
            }
        }
        13 => {
            let pools = value["content"]["pools"].as_array().unwrap();
            let has_sapling = value["content"]["members"]
                .as_array()
                .unwrap()
                .iter()
                .any(|m| {
                    m["review"]["inputs"]
                        .as_array()
                        .unwrap()
                        .iter()
                        .any(|i| i["pool"] == "sapling")
                });
            if has_sapling {
                assert_eq!(pools.len(), 4);
                let index = pools.iter().position(|p| p["pool"] == "sapling").unwrap();
                let mut omitted = pools.clone();
                omitted.remove(index);
                // Only the pool list changes. Every Sapling input remains intact.
                cases.push(set("/content/pools", json!(omitted)));
                cases.push(leaf(
                    &format!("/content/pools/{index}/pool"),
                    json!("orchard"),
                ));
            } else {
                assert_eq!(pools.len(), 3);
                assert!(pools.iter().all(|p| p["pool"] != "sapling"));
                cases.push(leaf("/content/pools/0/pool", json!("sapling")));
                cases.push(set("/content/pools", json!(&pools[1..])));
                let mut duplicate = pools.clone();
                duplicate.push(pools[0].clone());
                cases.push(set("/content/pools", json!(duplicate)));
            }
        }
        14 => {
            let path = "/content/verified_intermediates/0";
            assert!(
                value.pointer(path).is_some(),
                "verified linked edge control"
            );
            for key in ["parent_ordinal", "action_index", "value_zat"] {
                alter(&mut cases, value, format!("{path}/{key}"));
            }
            cases.push(set(&format!("{path}/pool"), json!("unknown")));
            cases.push(remove(&format!("{path}/value_zat")));
            let mut extra = value.pointer(path).unwrap().clone();
            extra["unknown"] = json!(true);
            cases.push(set(path, extra));
            cases.push(set("/content/verified_intermediates", json!([])));
            cases.push(set(
                "/content/verified_intermediates",
                json!([value.pointer(path).unwrap(), value.pointer(path).unwrap()]),
            ));
            let edges = value["content"]["verified_intermediates"]
                .as_array()
                .unwrap();
            if edges.len() == 2 {
                assert_eq!(edges[0]["parent_ordinal"], 0);
                assert_eq!(edges[1]["parent_ordinal"], 2);
                let mut swapped = edges.clone();
                swapped.swap(0, 1);
                let mut mutation = set("/content/verified_intermediates", json!(swapped));
                mutation.expected_changes = Some(vec![
                    "/content/verified_intermediates/0/parent_ordinal".into(),
                    "/content/verified_intermediates/1/parent_ordinal".into(),
                ]);
                cases.push(mutation);
            }
        }
        15 => {
            for path in [format!("{c}/round_name"), format!("{r}/round_name")] {
                for wrong in [
                    String::new(),
                    "a".repeat(385),
                    format!("{}a", "é".repeat(192)),
                ] {
                    cases.push(set(&path, json!(wrong)));
                }
                for scalar in [
                    char::from(0),
                    char::from(10),
                    char::from(13),
                    char::from(11),
                    char::from(12),
                    char::from_u32(0x85).unwrap(),
                    char::from_u32(0x2028).unwrap(),
                    char::from_u32(0x2029).unwrap(),
                    char::from_u32(0x61c).unwrap(),
                    char::from_u32(0x200e).unwrap(),
                    char::from_u32(0x200f).unwrap(),
                ]
                .into_iter()
                .chain(
                    (0x202a..=0x202e)
                        .chain(0x2066..=0x2069)
                        .map(|c| char::from_u32(c).unwrap()),
                ) {
                    cases.push(set(&path, json!(format!("title{scalar}"))));
                }
            }
        }
        16 => {
            for parent in [c, r] {
                for wrong in [json!(-1), json!(4294967296u64)] {
                    cases.push(set(&format!("{parent}/snapshot_height"), wrong));
                }
                for (key, wrong) in [
                    ("round_id", json!("00")),
                    ("hotkey_receiver", json!("00".repeat(42))),
                    ("hotkey_receiver", json!("zz".repeat(43))),
                ] {
                    cases.push(set(&format!("{parent}/{key}"), wrong));
                }
                for address in [
                    String::new(),
                    "a".repeat(129),
                    format!("{}a", "é".repeat(64)),
                ] {
                    cases.push(set(&format!("{parent}/hotkey_address"), json!(address)));
                }
            }
        }
        17 => {
            for parent in [c, r] {
                for wrong in [json!(0), json!(168_000_001u64), json!(u64::MAX)] {
                    cases.push(set(&format!("{parent}/ballot_count"), wrong));
                }
                alter(&mut cases, value, format!("{parent}/delegated_amount_zat"));
            }
        }
        18 => {
            for schema in [
                json!(0),
                json!(2),
                json!(3),
                json!(1.0),
                json!(2.0),
                json!("1"),
                json!(true),
                Value::Null,
            ] {
                cases.push(set(&format!("{r}/schema_version"), schema));
            }
            cases.push(remove(&format!("{r}/context_digest")));
            let mut extra = value.pointer(r).unwrap().clone();
            extra["unknown"] = json!(true);
            cases.push(set(r, extra));
            for key in [
                "request_id",
                "request_digest",
                "review_hash",
                "effect_hash",
                "shielded_sighash",
                "context_digest",
            ] {
                for wrong in [json!(true), json!("00"), json!("GG".repeat(32))] {
                    cases.push(set(&format!("{r}/{key}"), wrong));
                }
            }
            alter(&mut cases, value, format!("{r}/consensus_branch_id"));
        }
        19 => {
            let parent = "/content/members/1/review";
            cases.push(set(
                &format!("{parent}/network"),
                json!(
                    if value.pointer(&format!("{parent}/network")).unwrap() == "mainnet" {
                        "testnet"
                    } else {
                        "mainnet"
                    }
                ),
            ));
            alter(&mut cases, value, format!("{parent}/account_commitment"));
            alter(&mut cases, value, format!("{parent}/consensus_branch_id"));
        }
        20 => {
            for parent in [c, r, "/content/members/1/review"] {
                for key in [
                    "round_id",
                    "round_name",
                    "snapshot_height",
                    "hotkey_address",
                    "hotkey_receiver",
                ] {
                    alter(&mut cases, value, format!("{parent}/{key}"));
                }
            }
        }
        21 => {
            // Match the one-zat member edits in the Dart projection tests.
            for field in ["raw_amount_zat", "delegated_amount_zat"] {
                cases.push(leaf(&format!("{r}/{field}"), json!(1)));
            }
            for wrong in [json!(0), json!(12_499_999), json!(u64::MAX)] {
                cases.push(set(&format!("{r}/raw_amount_zat"), wrong));
            }
            alter(&mut cases, value, format!("{r}/ballot_count"));
            alter(&mut cases, value, format!("{r}/delegated_amount_zat"));
        }
        22 => {
            let path = format!("{r}/required_signatures");
            let sig = &value.pointer(&path).unwrap()[0];
            cases.push(set(&path, json!([])));
            cases.push(set(&path, json!([sig, sig])));
            cases.push(set(&format!("{path}/0/pool"), json!("orchard")));
            cases.push(set(&format!("{path}/0/action_index"), json!(1)));
            cases.push(set(&format!("{path}/0/action_index"), json!(true)));
            let mut extra = sig.clone();
            extra["unknown"] = json!(0);
            cases.push(set(&format!("{path}/0"), extra));
        }
        23 => {
            cases.push(leaf("/content/delegated_amount_zat", json!(1)));
            for parent in [c, r, "/content/members/1/review"] {
                for key in ["raw_amount_zat", "delegated_amount_zat", "ballot_count"] {
                    alter(&mut cases, value, format!("{parent}/{key}"));
                    cases.push(set(&format!("{parent}/{key}"), json!(u64::MAX)));
                    cases.push(set(
                        &format!("{parent}/{key}"),
                        json!(2_100_000_000_000_001u64),
                    ));
                }
            }
        }
        _ => panic!("non-PQ row"),
    }
    assert!(!cases.is_empty());
    cases
}

fn prove(row: u8, voting: bool) {
    prove_candidate(row, voting, false);
}

#[derive(Clone, Copy, Debug)]
enum PaymentControl {
    Linked,
    Ordinary,
    Sapling,
    OneTime,
    DifferingFlags,
    TwoEdges,
}

fn prove_candidate(row: u8, voting: bool, successor: bool) {
    let control = if matches!(row, 7 | 8) {
        PaymentControl::Ordinary
    } else {
        PaymentControl::Linked
    };
    prove_control(row, voting, successor, control);
}

fn prove_control(row: u8, voting: bool, successor: bool, control: PaymentControl) {
    let _guard = crate::lock_process_owner_for_test();
    let selection = match control {
        PaymentControl::Sapling
        | PaymentControl::OneTime
        | PaymentControl::DifferingFlags
        | PaymentControl::TwoEdges => super::super::tests::install_one_time_testnet_selection(),
        PaymentControl::Linked | PaymentControl::Ordinary => install_base_selection(),
    };
    if matches!(control, PaymentControl::OneTime) {
        assert_eq!(
            crate::vault_one_time_address_verification_policy_set(1),
            VaultNativeStatus::Ok
        );
    }
    let rounds = successor.then(independent_rounds);
    let request = rounds.as_ref().map_or_else(
        || retained_round_fixture(RetainedRoundCase::Ordinary).request,
        |rounds| rounds.first.clone(),
    );
    let first_scan = scan_begin(
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &request);
    let response = sign_response(&first, &selection);
    let metadata = Zeroizing::new(redisplay(&response).unwrap().metadata().to_vec());
    let (published, payload, identity, generation, origin, delivery) = {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.round.accepted.as_ref().unwrap();
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!("owner")
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!("response")
        };
        (
            Arc::downgrade(&accepted.accepted),
            Arc::downgrade(&responded.value.response),
            Arc::downgrade(accepted.selected_identity.as_ref().unwrap()),
            accepted.generation,
            accepted.origin,
            accepted.delivery,
        )
    };
    let next = if let Some(rounds) = &rounds {
        later_request(rounds)
    } else if voting {
        let index = if crate::selected_network() == NetworkId::Mainnet {
            2
        } else {
            6
        };
        crate::test_governance::recoverable::request(
            &crate::test_governance::recoverable::FIXTURES[index],
        )
    } else {
        match control {
            PaymentControl::Linked => {
                retained_round_fixture(RetainedRoundCase::LinkedTransparentParent).request
            }
            PaymentControl::Ordinary => {
                let source = retained_round_fixture(RetainedRoundCase::Ordinary).request;
                SigningRoundRequest::new(
                    LogicalOperationId::new([0xd4; 32]),
                    source.network(),
                    source.account_commitment(),
                    source.children().to_vec(),
                )
                .unwrap()
            }
            PaymentControl::Sapling => {
                vault_test_host::round_fixture::retained_public_request(include_bytes!(
                    "../../../../fixtures/sapling-self-only/ironwood/round-request.cbor"
                ))
            }
            PaymentControl::OneTime => {
                let round = vault_test_host::round_fixture::retained_public_request(
                    include_bytes!("../../../../fixtures/mobile/one-time-mixed-request.cbor"),
                );
                final_one_child_round(fixture_tests::current_public_request(
                    round.children()[0].request(),
                ))
            }
            PaymentControl::DifferingFlags => {
                vault_test_host::round_fixture::differing_flags_request()
            }
            PaymentControl::TwoEdges => vault_test_host::round_fixture::two_edge_request(),
        }
    };
    let begin = || {
        let scan = scan_begin(
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        feed(&scan.scan, &next);
        (camera_stopped(&scan.scan).unwrap().hidden, scan)
    };
    let activity_before = test_activity::counts();
    // Unmodified producer control: the same request reaches a pending candidate,
    // has no signing authority, and can be rolled back without rotating owners.
    let (hidden, _) = begin();
    let good = prepared_candidate(prepare_hidden(&hidden).unwrap());
    let snapshot = prepared_review(&good.candidate).unwrap();
    let value: Value = serde_json::from_slice(snapshot.review_json()).unwrap();
    if matches!(control, PaymentControl::DifferingFlags) {
        assert_eq!(
            value["content"]["members"][0]["review"]["change_index_unusual"],
            true
        );
        assert_eq!(
            value["content"]["members"][0]["change_index_unusual"],
            false
        );
        assert_eq!(value["content"]["change_index_unusual"], false);
    }
    let binding = snapshot.review_binding();
    drop(snapshot);
    let uncommitted = uncommitted_review_handle();
    assert!(approve(&uncommitted, binding).is_err());
    assert!(matches!(
        prepared_state(&good.candidate),
        Ok(RoundPreparedState::Prepared)
    ));
    assert_eq!(abort_prepared(&good.candidate), Ok(true));
    assert_eq!(test_activity::counts(), activity_before);
    let cases = match (row, control) {
        (7, PaymentControl::Sapling) => sapling_input_sources(&value),
        _ => matrix(row, voting, &value),
    };
    let count = cases.len();
    // Deduplicate only within this exact request/control/test. Executions from
    // different source requests are not claimed to be globally unique values.
    let unique = cases
        .iter()
        .map(|m| (&m.path, m.replacement.as_ref().map(Value::to_string)))
        .collect::<std::collections::HashSet<_>>()
        .len();
    let mut accepted_mutations = Vec::new();
    for mutation in cases {
        let label = mutation.path.clone();
        let (hidden, scan) = begin();
        let observed = Rc::new(RefCell::new(None));
        let hook_observed = Rc::clone(&observed);
        crate::spend_api::mutate_next_round_projection(Box::new(move |actual| {
            *hook_observed.borrow_mut() = Some(uncommitted_review_handle());
            mutation.apply(actual);
        }));
        match prepare_hidden(&hidden) {
            Err(VaultNativeStatus::BindingMismatch) => {}
            Ok(RoundPreparationOutcome::Prepared(candidate)) => {
                // Preserve the counterexample while cleaning the exact stage
                // so every independently missing field is exercised in RED.
                accepted_mutations.push(label.clone());
                assert_eq!(abort_prepared(&candidate.candidate), Ok(true));
            }
            _ => panic!("unexpected producer outcome for row {row} {label}"),
        }
        let attempted = observed
            .borrow_mut()
            .take()
            .expect("actual producer strict read-back reached");
        // No successful preparation/candidate or commit receipt escaped. Even
        // the internally allocated review handle cannot read or approve.
        assert!(review(&attempted).is_err(), "row {row} {label}");
        assert!(approve(&attempted, binding).is_err(), "row {row} {label}");
        assert!(scan_status(&scan.scan).is_err());
        {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = viewing.round.accepted.as_ref().unwrap();
            let owner = OWNER.get().unwrap().lock().unwrap();
            let SessionState::Round(round) = &owner.state else {
                panic!("retained owner")
            };
            let RoundSession::Responded(responded) = round.as_ref() else {
                panic!("precommit rejection must retain response")
            };
            assert!(published.ptr_eq(&Arc::downgrade(&accepted.accepted)));
            assert!(payload.ptr_eq(&Arc::downgrade(&responded.value.response)));
            assert!(identity.ptr_eq(&Arc::downgrade(
                accepted.selected_identity.as_ref().unwrap()
            )));
            assert_eq!(accepted.generation, generation);
            assert_eq!(accepted.origin, origin);
            assert_eq!(accepted.delivery, delivery);
            assert_eq!(responded.value.request_retire, first.request_retire.0);
            assert_eq!(responded.value.terminal_cancel, first.terminal_cancel.0);
            assert!(viewing.round.commit_receipt.is_none());
            assert!(viewing.round.closing.is_none());
            assert_eq!(viewing.round.worker_count(), 0);
        }
        assert_eq!(
            redisplay(&response).unwrap().metadata(),
            metadata.as_slice()
        );
        assert_eq!(
            test_activity::counts(),
            activity_before,
            "read/sign/commit must not run"
        );
    }
    // Counts and row IDs only: never log fixture review contents or hashes.
    let rejected = count - accepted_mutations.len();
    eprintln!(
        "producer proof row {row}, voting={voting}, successor={successor}, control={control:?}: {rejected}/{count} rejected executions; {unique} unique cases within control; 0 commits; exact predecessor retained"
    );
    terminal_cancel(first.terminal_cancel()).unwrap();
    assert!(payload.upgrade().is_none());
    assert!(published.upgrade().is_none());
    assert!(
        accepted_mutations.is_empty(),
        "row {row}: invalid projections reached prepared candidates: {accepted_mutations:?}"
    );
}

macro_rules! row_test {
    ($name:ident, $row:literal, $voting:literal) => {
        #[test]
        fn $name() {
            prove($row, $voting);
        }
    };
}
row_test!(producer_row_01_payment_round_relations, 1, false);
row_test!(producer_row_01_voting_round_relations, 1, true);
#[test]
fn producer_row_01_payment_independent_identity() {
    prove_candidate(1, false, true);
}
row_test!(producer_row_02_payment_closed_schema, 2, false);
row_test!(producer_row_02_voting_closed_schema, 2, true);
row_test!(producer_row_03_payment_member_ordinals, 3, false);
row_test!(producer_row_03_voting_member_ordinals, 3, true);
row_test!(producer_row_05_payment_schema_booleans, 5, false);
row_test!(producer_row_06_payment_network, 6, false);
row_test!(producer_row_07_payment_inputs, 7, false);
#[test]
fn producer_row_07_payment_one_time_input_relations() {
    prove_control(7, false, false, PaymentControl::OneTime);
}
#[test]
fn producer_row_07_payment_sapling_input_sources() {
    prove_control(7, false, false, PaymentControl::Sapling);
}
row_test!(producer_row_08_payment_opaque_outputs, 8, false);
row_test!(producer_row_09_payment_fee_warning, 9, false);
row_test!(producer_row_10_payment_change_index, 10, false);
row_test!(producer_row_11_payment_amounts, 11, false);
row_test!(producer_row_12_payment_pool_amounts, 12, false);
row_test!(producer_row_13_payment_pool_set, 13, false);
#[test]
fn producer_row_13_payment_sapling_positive_pool_set() {
    prove_control(13, false, false, PaymentControl::Sapling);
}
row_test!(producer_row_14_payment_intermediates, 14, false);
row_test!(producer_row_15_voting_title, 15, true);
row_test!(producer_row_16_voting_identity_address, 16, true);
row_test!(producer_row_17_voting_ballots, 17, true);
row_test!(producer_row_18_voting_member_schema, 18, true);
row_test!(producer_row_19_voting_member_identity, 19, true);
row_test!(producer_row_20_voting_aggregate_identity, 20, true);
row_test!(producer_row_21_voting_quantization, 21, true);
row_test!(producer_row_22_voting_signature_shape, 22, true);
row_test!(producer_row_23_voting_totals, 23, true);

#[test]
fn producer_row_10_raw_unusual_flag_remains_true_when_linked_terminal_is_false() {
    prove_control(10, false, false, PaymentControl::DifferingFlags);
}

#[test]
fn producer_row_14_two_distinct_edges_reject_fixed_cardinality_order_swap() {
    prove_control(14, false, false, PaymentControl::TwoEdges);
}

fn replace_member_pczt(
    request: &SigningRoundRequest,
    changed: usize,
    pczt: Vec<u8>,
) -> SigningRoundRequest {
    let children = request
        .children()
        .iter()
        .enumerate()
        .map(|(index, child)| {
            let member = if index == changed {
                SigningRequest::new(
                    child.request().request_id,
                    request.network(),
                    request.account_commitment(),
                    pczt.clone(),
                )
                .unwrap()
            } else {
                child.request().clone()
            };
            SigningRoundRequestChild::new(index as u32, member)
        })
        .collect();
    SigningRoundRequest::new(
        request.operation_id(),
        request.network(),
        request.account_commitment(),
        children,
    )
    .unwrap()
}

fn changed_voting_context(
    request: &SigningRoundRequest,
    member: usize,
    change: impl FnOnce(&mut vault_core::governance::GovernanceContext),
) -> SigningRoundRequest {
    use vault_core::governance::{GovernanceContext, context_key};
    let source = pczt::Pczt::parse(request.children()[member].request().pczt()).unwrap();
    let mut context =
        GovernanceContext::decode(source.global().proprietary().get(context_key()).unwrap())
            .unwrap();
    let title = context.round_name.clone();
    change(&mut context);
    // A different title needs a matching memo even in synthetic producer tests.
    let source = if title != context.round_name {
        let raw: u64 = context.real_notes.iter().map(|note| note.value_zat).sum();
        let memo = format!(
            "I am authorizing this hotkey managed by my wallet to vote on {}.\nAmount: {}.{:08} ZEC.",
            context.round_name,
            raw / 100_000_000,
            raw % 100_000_000
        );
        let mut wire = serde_json::to_value(pczt::v2::Pczt::try_from(source).unwrap()).unwrap();
        wire["ironwood"]["actions"][0]["output"]["enc_ciphertext"] =
            serde_json::json!({"MemoPlaintext": memo.as_bytes()});
        pczt::Pczt::parse(
            &serde_json::from_value::<pczt::v2::Pczt>(wire)
                .unwrap()
                .serialize(),
        )
        .unwrap()
    } else {
        source
    };
    let encoded = context.encode().unwrap();
    let updated = pczt::roles::updater::Updater::new(source)
        .update_global_with(|mut global| {
            global.set_proprietary(context_key().into(), encoded);
        })
        .finish()
        .serialize()
        .unwrap();
    replace_member_pczt(request, member, updated)
}

fn prove_source_rejection(
    control: SigningRoundRequest,
    changed: SigningRoundRequest,
    expected: VaultNativeStatus,
) {
    let _selection_guard = crate::lock_process_owner_for_test();
    let selection = super::super::tests::install_one_time_testnet_selection();
    let predecessor = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let initial = scan_begin(
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(initial.scan, &predecessor);
    let response = sign_response(&first, &selection);
    let metadata = redisplay(&response).unwrap().metadata().to_vec();
    let (published, identity, generation, origin, delivery) = {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.round.accepted.as_ref().unwrap();
        (
            Arc::downgrade(&accepted.accepted),
            Arc::downgrade(accepted.selected_identity.as_ref().unwrap()),
            accepted.generation,
            accepted.origin,
            accepted.delivery,
        )
    };
    let activity = test_activity::counts();
    let begin = |request: &SigningRoundRequest| {
        let scan = scan_begin(
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        feed(&scan.scan, request);
        (camera_stopped(&scan.scan).unwrap().hidden, scan)
    };
    let (hidden, _) = begin(&control);
    let candidate = prepared_candidate(prepare_hidden(&hidden).unwrap());
    assert!(prepared_review(&candidate.candidate).is_ok());
    assert_eq!(abort_prepared(&candidate.candidate), Ok(true));
    assert_ne!(control.round_digest(), changed.round_digest());
    let (hidden, scan) = begin(&changed);
    assert_eq!(prepare_hidden(&hidden).err(), Some(expected));
    assert!(scan_status(&scan.scan).is_err());
    assert_eq!(test_activity::counts(), activity);
    assert_eq!(redisplay(&response).unwrap().metadata(), metadata);
    {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.round.accepted.as_ref().unwrap();
        assert!(published.ptr_eq(&Arc::downgrade(&accepted.accepted)));
        assert!(identity.ptr_eq(&Arc::downgrade(
            accepted.selected_identity.as_ref().unwrap()
        )));
        assert_eq!(
            (accepted.generation, accepted.origin, accepted.delivery),
            (generation, origin, delivery)
        );
        assert_eq!(accepted.request_retire, first.request_retire.0);
        assert_eq!(accepted.terminal_cancel, first.terminal_cancel.0);
        assert!(viewing.round.commit_receipt.is_none());
        assert!(viewing.round.closing.is_none());
        assert_eq!(viewing.round.worker_count(), 0);
    }
    terminal_cancel(first.terminal_cancel()).unwrap();
}

#[test]
fn producer_row_07_malformed_pczt_rejects_before_projection_and_keeps_predecessor() {
    let control = vault_test_host::round_fixture::differing_flags_request();
    let changed = replace_member_pczt(&control, 0, vec![0]);
    prove_source_rejection(control, changed, VaultNativeStatus::InvalidInput);
}

#[test]
fn producer_row_15_exact_384_byte_multibyte_title_reaches_real_prepare_hidden() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = super::super::tests::install_one_time_testnet_selection();
    let original = crate::test_governance::recoverable::request(
        &crate::test_governance::recoverable::FIXTURES[6],
    );
    let title = "é".repeat(192);
    assert_eq!(title.len(), 384);
    let mut request = original;
    for member in 0..request.children().len() {
        request = changed_voting_context(&request, member, |c| c.round_name = title.clone());
    }
    assert!(
        request
            .children()
            .iter()
            .map(|c| c.request().pczt().len())
            .sum::<usize>()
            <= vault_protocol::MAX_SIGNING_TOTAL_PCZT_BYTES
    );
    assert!(request.encode().unwrap().len() <= vault_protocol::MAX_SIGNING_ENVELOPE_BYTES);
    let activity = test_activity::counts();
    let scan = scan_begin(
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    feed(&scan.scan, &request);
    let hidden = camera_stopped(&scan.scan).unwrap().hidden;
    let candidate = prepared_candidate(prepare_hidden(&hidden).unwrap());
    let snapshot = prepared_review(&candidate.candidate).unwrap();
    let value: Value = serde_json::from_slice(snapshot.review_json()).unwrap();
    assert_eq!(value["content"]["round_name"], title);
    for member in value["content"]["members"].as_array().unwrap() {
        assert_eq!(member["review"]["round_name"], title);
    }
    drop(snapshot);
    assert_eq!(abort_prepared(&candidate.candidate), Ok(false));
    assert_eq!(test_activity::counts(), activity);
}

#[test]
fn producer_row_20_source_title_disagreement_keeps_predecessor() {
    let control = crate::test_governance::recoverable::request(
        &crate::test_governance::recoverable::FIXTURES[6],
    );
    let changed = changed_voting_context(&control, 1, |context| context.round_name.push('x'));
    prove_source_rejection(control, changed, VaultNativeStatus::BindingMismatch);
}

#[test]
fn producer_row_20_source_election_disagreement_keeps_predecessor() {
    let control = crate::test_governance::recoverable::request(
        &crate::test_governance::recoverable::FIXTURES[6],
    );
    let changed = changed_voting_context(&control, 1, |context| context.round_id[0] ^= 1);
    prove_source_rejection(control, changed, VaultNativeStatus::InvalidInput);
}

#[test]
fn producer_row_20_source_snapshot_disagreement_keeps_predecessor() {
    let control = crate::test_governance::recoverable::request(
        &crate::test_governance::recoverable::FIXTURES[6],
    );
    let changed = changed_voting_context(&control, 1, |context| context.snapshot_height += 1);
    prove_source_rejection(control, changed, VaultNativeStatus::BindingMismatch);
}

fn changed_voting_output(
    request: &SigningRoundRequest,
    change: impl FnOnce(&mut Value),
) -> SigningRoundRequest {
    let source = pczt::Pczt::parse(request.children()[1].request().pczt()).unwrap();
    let mut value = serde_json::to_value(pczt::v2::Pczt::try_from(source).unwrap()).unwrap();
    change(&mut value["ironwood"]["actions"][0]["output"]);
    let changed = serde_json::from_value::<pczt::v2::Pczt>(value)
        .unwrap()
        .serialize();
    replace_member_pczt(request, 1, changed)
}

#[test]
fn producer_row_20_source_address_substitution_keeps_predecessor() {
    let control = crate::test_governance::recoverable::request(
        &crate::test_governance::recoverable::FIXTURES[6],
    );
    let changed = changed_voting_output(&control, |output| {
        let address = output["user_address"].as_str().unwrap();
        let mut changed = address.to_owned();
        let last = changed.pop().unwrap();
        changed.push(if last == 'q' { 'p' } else { 'q' });
        output["user_address"] = json!(changed);
    });
    // The source address must exactly spell its verified receiver, before
    // aggregate member identity can be admitted or a review can escape.
    prove_source_rejection(control, changed, VaultNativeStatus::InvalidInput);
}

#[test]
fn producer_row_20_source_receiver_substitution_keeps_predecessor() {
    let control = crate::test_governance::recoverable::request(
        &crate::test_governance::recoverable::FIXTURES[6],
    );
    let changed = changed_voting_output(&control, |output| {
        let receiver = output["recipient"].as_array_mut().unwrap();
        assert_eq!(receiver.len(), 43);
        receiver[42] = json!(receiver[42].as_u64().unwrap() ^ 1);
    });
    prove_source_rejection(control, changed, VaultNativeStatus::InvalidInput);
}

fn pq_matrix(value: &Value) -> Vec<Mutation> {
    let mut cases = matrix(1, false, value);
    cases.extend(matching_closed_record_sequences(value));
    for path in [
        "",
        "/projected_response_geometry",
        "/content",
        "/content/outputs/0",
    ] {
        let object = value.pointer(path).unwrap().as_object().unwrap();
        for key in object.keys() {
            cases.push(remove(&format!("{path}/{key}")));
        }
        let mut extra = value.pointer(path).unwrap().clone();
        extra
            .as_object_mut()
            .unwrap()
            .insert("unknown".into(), json!(true));
        cases.push(set(path, extra));
    }
    for (path, wrong) in [
        ("/schema_version", json!(2)),
        ("/profile", json!("signing_round_v1")),
        ("/purpose", json!("payment")),
        ("/member_count", json!(0)),
        ("/member_count", json!(2)),
        ("/projected_response_geometry/max_qr_side", json!(1)),
        ("/projected_response_geometry/qr_payload_bytes", json!(1)),
    ] {
        cases.push(leaf(path, wrong));
    }
    for path in [
        "/projected_response_geometry/canonical_bytes",
        "/projected_response_geometry/fragment_count",
    ] {
        cases.push(leaf(path, changed(value.pointer(path).unwrap())));
    }
    for (key, original) in value["content"].as_object().unwrap() {
        if key != "outputs" {
            cases.push(leaf(&format!("/content/{key}"), changed(original)));
        }
    }
    for (key, original) in value["content"]["outputs"][0].as_object().unwrap() {
        cases.push(leaf(
            &format!("/content/outputs/0/{key}"),
            changed(original),
        ));
    }
    for key in [
        "input_zat",
        "headline_zat",
        "recipient_count",
        "fee_zat",
        "total_leaving_zat",
        "kept_zat",
    ] {
        for wrong in [
            Value::Null,
            json!(true),
            json!(-1),
            json!(0.5),
            json!("18446744073709551616"),
        ] {
            cases.push(leaf(&format!("/content/{key}"), wrong));
        }
    }
    for key in ["fee_above_standard", "change_index_unusual"] {
        for wrong in [Value::Null, json!(0), json!("true")] {
            cases.push(leaf(&format!("/content/{key}"), wrong));
        }
    }
    cases.push(set("/content/outputs", json!([])));
    let outputs = value["content"]["outputs"].as_array().unwrap();
    let mut extra = outputs.clone();
    extra.push(outputs[0].clone());
    cases.push(set("/content/outputs", json!(extra)));
    if outputs.len() > 1 && outputs[0] != outputs[1] {
        let mut swapped = outputs.clone();
        swapped.swap(0, 1);
        cases.push(set("/content/outputs", json!(swapped)));
    }
    cases
}

fn prove_pq(family: &str) {
    use vault_protocol::pq_transparent::PqTransparentRequest;
    let _guard = crate::lock_process_owner_for_test();
    let selection = super::super::tests::install_one_time_testnet_selection();
    let predecessor = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let scan = scan_begin(
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(scan.scan, &predecessor);
    let response = sign_response(&first, &selection);
    let metadata = redisplay(&response).unwrap().metadata().to_vec();
    let frame = response_frame(&response, 0).unwrap().modules().to_vec();
    let (published, payload, identity, generation, origin, delivery) = {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.round.accepted.as_ref().unwrap();
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!("predecessor")
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!("response")
        };
        (
            Arc::downgrade(&accepted.accepted),
            Arc::downgrade(&responded.value.response),
            Arc::downgrade(accepted.selected_identity.as_ref().unwrap()),
            accepted.generation,
            accepted.origin,
            accepted.delivery,
        )
    };
    let raw = std::fs::read(
        std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(format!(
            "../../fixtures/hash-domains-v1/adapter-contracts/pq-inputs/{family}.request.cbor"
        )),
    )
    .unwrap();
    let original = PqTransparentRequest::decode(&raw).unwrap();
    let request = PqTransparentRequest::new(
        vault_protocol::RequestId::new([0xf4; 32]),
        original.network(),
        original.account_commitment(),
        original.pczt(),
        &original.funding().collect::<Vec<_>>(),
    )
    .unwrap();
    let mut encoder =
        vault_protocol::UrFragmentEncoder::for_pq_transparent_request(&request, 200).unwrap();
    let fragments = (0..encoder.fragment_count())
        .map(|_| encoder.next_fragment().unwrap())
        .collect::<Vec<_>>();
    let begin = || {
        let scan = scan_begin(
            SpendPolicy::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        for fragment in &fragments {
            scan_frame(&scan.scan, fragment).unwrap();
        }
        (camera_stopped(&scan.scan).unwrap().hidden, scan)
    };
    let activity = test_activity::counts();
    let (hidden, _) = begin();
    let candidate = prepared_candidate(prepare_hidden(&hidden).unwrap());
    let snapshot = prepared_review(&candidate.candidate).unwrap();
    let value: Value = serde_json::from_slice(snapshot.review_json()).unwrap();
    assert_eq!(value["purpose"], "pq_transparent");
    assert_eq!(value["member_count"], 1);
    assert_eq!(
        value["request_digest"],
        hex::encode(request.request_digest().as_bytes())
    );
    let binding = snapshot.review_binding();
    drop(snapshot);
    assert_eq!(abort_prepared(&candidate.candidate), Ok(true));
    let cases = pq_matrix(&value);
    let count = cases.len();
    let mut accepted_mutations = Vec::new();
    for mutation in cases {
        let label = mutation.path.clone();
        let (hidden, scan) = begin();
        let observed = Rc::new(RefCell::new(None));
        let hook = Rc::clone(&observed);
        crate::spend_api::mutate_next_round_projection(Box::new(move |actual| {
            *hook.borrow_mut() = Some(uncommitted_review_handle());
            mutation.apply(actual);
        }));
        match prepare_hidden(&hidden) {
            Err(VaultNativeStatus::BindingMismatch) => {}
            Ok(RoundPreparationOutcome::Prepared(candidate)) => {
                accepted_mutations.push(label.clone());
                assert_eq!(abort_prepared(&candidate.candidate), Ok(true));
            }
            _ => panic!("unexpected PQ producer outcome at {label}"),
        }
        let attempted = observed
            .borrow_mut()
            .take()
            .expect("PQ producer projection reached");
        assert!(review(&attempted).is_err());
        assert!(approve(&attempted, binding).is_err());
        assert!(scan_status(&scan.scan).is_err());
        assert_eq!(test_activity::counts(), activity);
        assert_eq!(redisplay(&response).unwrap().metadata(), metadata);
        assert_eq!(response_frame(&response, 0).unwrap().modules(), frame);
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.round.accepted.as_ref().unwrap();
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!("predecessor")
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!("response")
        };
        assert!(published.ptr_eq(&Arc::downgrade(&accepted.accepted)));
        assert!(payload.ptr_eq(&Arc::downgrade(&responded.value.response)));
        assert!(identity.ptr_eq(&Arc::downgrade(
            accepted.selected_identity.as_ref().unwrap()
        )));
        assert_eq!(
            (accepted.generation, accepted.origin, accepted.delivery),
            (generation, origin, delivery)
        );
        assert_eq!(responded.value.request_retire, first.request_retire.0);
        assert_eq!(responded.value.terminal_cancel, first.terminal_cancel.0);
        assert!(viewing.round.commit_receipt.is_none() && viewing.round.closing.is_none());
        assert_eq!(viewing.round.worker_count(), 0);
    }
    eprintln!(
        "PQ producer {family}: {}/{count} rejected; no material/sign/commit activity; exact predecessor and frame retained",
        count - accepted_mutations.len()
    );
    terminal_cancel(first.terminal_cancel()).unwrap();
    assert!(
        accepted_mutations.is_empty(),
        "PQ matching sequences reached prepared candidates: {accepted_mutations:?}"
    );
}

#[test]
fn producer_row_04_pq_send_closed_readback() {
    prove_pq("send");
}
#[test]
fn producer_row_04_pq_move_in_closed_readback() {
    prove_pq("move_in");
}
#[test]
fn producer_row_04_pq_move_out_closed_readback() {
    prove_pq("move_out");
}
#[test]
fn producer_row_04_pq_shielding_closed_readback() {
    prove_pq("shielding");
}
