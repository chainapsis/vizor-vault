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
                "roundCount",
                "round_index",
                "first_ordinal",
                "end_ordinal",
                "final_round",
            ] {
                alter(&mut cases, value, format!("/{key}"));
            }
            cases.push(set(
                "/expected_prefix_digest",
                if value["expected_prefix_digest"].is_null() {
                    json!("00".repeat(32))
                } else {
                    Value::Null
                },
            ));
            if !value["expected_prefix_digest"].is_null() {
                cases.push(leaf(
                    "/expected_prefix_digest",
                    changed(&value["expected_prefix_digest"]),
                ));
            }
            cases.push(set("/projected_prefix_digest", json!("00".repeat(32))));
        }
        2 => {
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
            cases.push(set(&format!("{m}/global_ordinal"), json!(9)));
            cases.push(set(
                "/content/members/1/global_ordinal",
                value["content"]["members"][0]["global_ordinal"].clone(),
            ));
        }
        5 => {
            for schema in [0, 2, 4] {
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
                alter(&mut cases, value, path);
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
            for schema in [1, 3] {
                cases.push(set(&format!("{r}/schema_version"), json!(schema)));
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
        PaymentControl::Sapling | PaymentControl::OneTime => {
            super::super::tests::install_one_time_testnet_selection()
        }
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
                let original = source.manifest().unwrap();
                let manifest = LogicalSigningManifest::new(
                    LogicalOperationId::new([0xd4; 32]),
                    source.network(),
                    source.account_commitment(),
                    original.children().to_vec(),
                    original.rounds().to_vec(),
                    original.edges().to_vec(),
                )
                .unwrap();
                SigningRoundRequest::round_zero(manifest, source.children().to_vec()).unwrap()
            }
            PaymentControl::Sapling => SigningRoundRequest::decode(include_bytes!(
                "../../../../fixtures/sapling-self-only/ironwood/round-request.cbor"
            ))
            .unwrap(),
            PaymentControl::OneTime => {
                let vault_protocol::Message::SigningRoundRequest(round) =
                    vault_protocol::Message::decode_for_ur_type(
                        vault_protocol::UrMessageType::RoundRequest.as_str(),
                        include_bytes!("../../../../fixtures/mobile/one-time-mixed-request.cbor"),
                    )
                    .unwrap()
                else {
                    panic!("public one-time fixture")
                };
                final_one_child_round(fixture_tests::current_public_request(
                    round.children()[0].request(),
                ))
            }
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
    // Unmodified producer control: the same request reaches a pending candidate,
    // has no signing authority, and can be rolled back without rotating owners.
    let (hidden, _) = begin();
    let good = prepared_candidate(prepare_hidden(&hidden).unwrap());
    let snapshot = prepared_review(&good.candidate).unwrap();
    let value: Value = serde_json::from_slice(snapshot.review_json()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let uncommitted = uncommitted_review_handle();
    assert!(approve(&uncommitted, binding).is_err());
    assert!(matches!(
        prepared_state(&good.candidate),
        Ok(RoundPreparedState::Prepared)
    ));
    assert_eq!(abort_prepared(&good.candidate), Ok(true));
    let cases = matrix(row, voting, &value);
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
fn producer_row_01_payment_successor_prefix() {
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
