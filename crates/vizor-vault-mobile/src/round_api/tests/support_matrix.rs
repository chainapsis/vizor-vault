//! The cross-app support matrix in fixtures/support-matrix/v1.json.
//!
//! Every row runs its sample through the live native review on each listed
//! network. The row's coordinates, review kind and total rule are derived from
//! that review, never read from the sample's labels. Wallet reads the same file
//! to check which of these requests it can create.

use super::*;
use crate::round_api::pq_tests::{account_for, install_on, move_in, move_out, shielding};
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};
use vizor_vault_test_host::pq_wallet::{
    EXPIRY_HEIGHT, Output, Payment, PqWallet, Receiver, Unsigned,
};

const MATRIX: &str = "../../fixtures/support-matrix/v1.json";

fn matrix() -> Value {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(MATRIX);
    serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap()
}

fn strings(value: &Value) -> Vec<&str> {
    value
        .as_array()
        .unwrap()
        .iter()
        .map(|item| item.as_str().unwrap())
        .collect()
}

fn network_id(name: &str) -> NetworkId {
    match name {
        "mainnet" => NetworkId::Mainnet,
        "testnet" => NetworkId::Testnet,
        other => panic!("unknown network {other}"),
    }
}

struct Derived {
    mode: &'static str,
    funding: &'static str,
    recipient: &'static str,
    output_pool: Option<&'static str>,
    review: String,
    total_rule: &'static str,
}

enum Outcome {
    Reviewed(Vec<Value>),
    Refused(VaultNativeStatus),
}

fn select(network: NetworkId) -> fixture_tests::InstalledSelection {
    let selection = match network {
        NetworkId::Mainnet => install_base_selection(),
        NetworkId::Testnet => install_one_time_testnet_selection(),
    };
    assert_eq!(crate::selected_network(), network);
    selection
}

fn run_round(request: SigningRoundRequest, policy: SpendPolicy) -> Outcome {
    match prepare_request(request, policy, limits()) {
        Ok(begun) => {
            let snapshot = review(begun.review()).unwrap();
            let shown = serde_json::from_slice(snapshot.review_json()).unwrap();
            drop(snapshot);
            terminal_cancel(begun.terminal_cancel()).unwrap();
            Outcome::Reviewed(vec![shown])
        }
        Err(status) => Outcome::Refused(status),
    }
}

fn retained(case: &str, network: NetworkId) -> Outcome {
    // The retained shielded-parent capture is Testnet; Mainnet builds the same
    // pair live.
    if case == "linked_shielded_parent" && network == NetworkId::Mainnet {
        return shielded_parent_tex(network);
    }
    let case = match case {
        "ordinary" => RetainedRoundCase::Ordinary,
        "self_payment" => RetainedRoundCase::SelfPayment,
        "ordinary_transparent_input" => RetainedRoundCase::OrdinaryTransparentInput,
        "ephemeral_refund_shielding" => RetainedRoundCase::EphemeralRefundShielding,
        "linked_transparent_parent" => RetainedRoundCase::LinkedTransparentParent,
        "linked_shielded_parent" => RetainedRoundCase::LinkedShieldedParent,
        // The same row shape from a coin of each transparent key scope.
        "shielding" => {
            return all([
                "shield_external",
                "shield_internal",
                "ephemeral_refund_shielding",
            ]
            .map(|case| retained(case, network)));
        }
        "shield_external" => RetainedRoundCase::ShieldExternal,
        "shield_internal" => RetainedRoundCase::ShieldInternal,
        other => panic!("unknown retained sample {other}"),
    };
    let _guard = crate::lock_process_owner_for_test();
    let _selection = select(network);
    let fixture = retained_round_fixture(case);
    assert_eq!(fixture.network, network);
    run_round(fixture.request, SpendPolicy::provisional(network))
}

/// Every capture of one row must be reviewed.
fn all(outcomes: impl IntoIterator<Item = Outcome>) -> Outcome {
    let mut reviews = Vec::new();
    for outcome in outcomes {
        match outcome {
            Outcome::Reviewed(shown) => reviews.extend(shown),
            refused => return refused,
        }
    }
    Outcome::Reviewed(reviews)
}

/// The retained Immediate migration captures of the public account: every
/// Orchard note to the account's own Ironwood address, with no change.
fn immediate_migration(network: NetworkId) -> Outcome {
    let name = match network {
        NetworkId::Mainnet => "main",
        NetworkId::Testnet => "test",
    };
    all([3, 17].map(|inputs| {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(format!(
            "../../fixtures/hash-domains-v1/native-immediate-producer/{name}-immediate-{inputs}/request.pb"
        ));
        let request = SigningRoundRequest::decode(&std::fs::read(path).unwrap()).unwrap();
        let _guard = crate::lock_process_owner_for_test();
        let _selection = select(network);
        let outcome = run_round(request, SpendPolicy::provisional(network));
        if let Outcome::Reviewed(reviews) = &outcome {
            let content = &reviews[0]["content"];
            let review = &content["members"][0]["review"];
            let notes = review["inputs"].as_array().unwrap();
            assert_eq!(notes.iter().filter(|n| zat(&n["value_zat"]) > 0).count(), inputs);
            // No change and nothing external: only the fee leaves.
            assert_eq!(content["total_leaving_zat"], content["fee_zat"]);
            assert!(
                review["outputs"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .filter(|output| zat(&output["amount_zat"]) > 0)
                    .all(|output| output["role"] == "owned_internal")
            );
        }
        outcome
    }))
}

/// One ordinary payment, built live for the public account.
fn payment_shape(case: &str, network: NetworkId) -> Outcome {
    use vizor_vault_test_host::fixture::{PaymentFunding as From, PaymentRecipient as To};
    let (funding, recipient) = match case {
        "note_external_transparent" => (From::IronwoodNote, To::ExternalTransparent),
        "note_own_transparent" => (From::IronwoodNote, To::OwnTransparent),
        "coin_external_ironwood" => (From::TransparentCoin, To::ExternalIronwood),
        "coin_own_transparent" => (From::TransparentCoin, To::OwnTransparent),
        other => panic!("unknown payment sample {other}"),
    };
    let pczt = vizor_vault_test_host::fixture::build_vault_nu7_payment_signer_pczt(
        network, funding, recipient,
    )
    .unwrap();
    live_nu7(0x73, pczt, network)
}

/// One payment to several external receivers, built live for the public
/// account.
fn multiple_recipients(network: NetworkId) -> Outcome {
    let built =
        vizor_vault_test_host::fixture::build_multiple_recipient_vault_nu7_fixture_for_seed_and_network(
            &vizor_vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
            4,
            network,
        )
        .unwrap();
    live_nu7(0x74, built.signer_pczt, network)
}

fn live_nu7(id: u8, pczt: Vec<u8>, network: NetworkId) -> Outcome {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = select(network);
    let account = fixture_tests::public_bip39_vault(network)
        .account_export()
        .unwrap();
    let request = SigningRequest::new(
        RequestId::new([id; 32]),
        network,
        account.account_commitment,
        pczt,
    )
    .unwrap();
    run_round(
        fixture_tests::final_one_child_round(request),
        SpendPolicy::provisional_exact(network, vizor_vault_core::SupportedConsensusBranch::Nu7),
    )
}

/// The retained public Sapling captures are Testnet NU7 rounds.
fn sapling(family: &str, case: &str, network: NetworkId) -> Outcome {
    assert_eq!(
        network,
        NetworkId::Testnet,
        "Sapling samples are Testnet only"
    );
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures");
    let path = root.join(family).join(case).join("round-request.pb");
    let request = vizor_vault_test_host::round_fixture::retained_public_request(
        &std::fs::read(path).unwrap(),
    );
    let _guard = crate::lock_process_owner_for_test();
    let _selection = select(network);
    let policy = if family == "sapling-payments" {
        SpendPolicy::provisional_exact(network, vizor_vault_core::SupportedConsensusBranch::Nu7)
    } else {
        SpendPolicy::provisional(network)
    };
    run_round(request, policy)
}

fn member(id: u8, pczt: Vec<u8>, network: NetworkId) -> SigningRequest {
    let account = fixture_tests::public_bip39_vault(network)
        .account_export()
        .unwrap();
    SigningRequest::new(
        RequestId::new([id; 32]),
        network,
        account.account_commitment,
        pczt,
    )
    .unwrap()
}

/// A funding member and the TEX member that spends its ephemeral coin.
fn linked_round(parent: &[u8], child: &[u8], network: NetworkId) -> Outcome {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = select(network);
    let children: Vec<_> = [parent, child]
        .into_iter()
        .zip(0u8..)
        .map(|(pczt, ordinal)| {
            let pczt = vizor_vault_test_host::fixture::signer_view_bytes(pczt).unwrap();
            SigningRoundRequestChild::new(ordinal.into(), member(0x81 + ordinal, pczt, network))
        })
        .collect();
    let request = SigningRoundRequest::new(
        LogicalOperationId::new([0x83; 32]),
        network,
        children[0].request().account_commitment,
        children,
    )
    .unwrap();
    run_round(request, SpendPolicy::provisional(network))
}

fn shielded_parent_tex(network: NetworkId) -> Outcome {
    let linked =
        vizor_vault_test_host::round_tex_fixture::build_owned_round_tex_fixture_for_seed_and_network(
            &vizor_vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
            network,
        )
        .unwrap();
    linked_round(&linked.funding_pczt, &linked.payment_pczt, network)
}

fn sapling_tex(network: NetworkId) -> Outcome {
    let (parent, child, _) = vizor_vault_test_host::sapling_tex_fixture::pair_on(network);
    linked_round(&parent, &child, network)
}

/// The Mainnet counterpart of the retained Testnet Sapling captures, built live
/// with owned padding.
fn sapling_live(case: &str, network: NetworkId) -> Outcome {
    use vizor_vault_test_host::sapling_signing_measurement::{Destination, build_public_nu7};
    let destination = match case {
        "external-ironwood" => Destination::ExternalIronwood,
        "transparent" => Destination::Transparent,
        "owned-transparent" => Destination::OwnedTransparent,
        "ironwood" => Destination::Ironwood,
        "sapling" => Destination::Sapling,
        "orchard" => Destination::Orchard,
        other => panic!("unknown Sapling sample {other}"),
    };
    let pczt = build_public_nu7(network, 2, destination)
        .unwrap()
        .serialize()
        .unwrap();
    live_nu7(
        0x75,
        vizor_vault_test_host::fixture::signer_view_bytes(&pczt).unwrap(),
        network,
    )
}

/// A Sapling note paying a Quantum-Safe output, which only version 7 can carry.
fn sapling_quantum_safe(case: &str, network: NetworkId) -> Outcome {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_on(network);
    let wallet = PqWallet::public_on(network, "").unwrap();
    let (key, origin) = match case {
        "external" => (PqWallet::public_on(network, "other").unwrap(), None),
        "own" => (
            PqWallet::public_on(network, "").unwrap(),
            Some(wallet.origin(0).unwrap()),
        ),
        other => panic!("unknown Sapling Quantum-Safe sample {other}"),
    };
    let pczt = wallet
        .build_sapling_funded(&Output {
            to: Receiver::PqTransparent(key.commitment(0).unwrap()),
            value: Some(300_000),
            origin,
        })
        .unwrap();
    let request = SigningRequest::new(
        RequestId::new([0x76; 32]),
        network,
        account_for(network, None),
        pczt,
    )
    .unwrap();
    run_round(
        fixture_tests::final_one_child_round(request),
        SpendPolicy::provisional_exact(network, vizor_vault_core::SupportedConsensusBranch::Nu8),
    )
}

pub(super) fn build_coin_case(case: &str, network: NetworkId) -> SigningRoundRequest {
    let wallet = PqWallet::public_on(network, "").unwrap();
    let paying = |edit: &dyn Fn(&mut vizor_vault_test_host::pq_wallet::Payment)| -> Unsigned {
        let mut payment = wallet.payment().unwrap();
        edit(&mut payment);
        wallet.build(&payment).unwrap()
    };
    let external_send = || {
        let other = PqWallet::public_on(network, "other").unwrap();
        let mut payment = wallet.move_in(2).unwrap();
        for output in &mut payment.outputs {
            output.to = Receiver::PqTransparent(other.commitment(0).unwrap());
            output.origin = None;
        }
        wallet.build(&payment).unwrap()
    };
    match case {
        "move_out_send" => {
            coin_request(network, vec![move_out(&wallet).pczt, external_send().pczt])
        }
        "batch_send" | "batch_shielding" | "mixed" | "mixed_recipients" | "send_and_shield" => {
            let mut first = if case == "batch_shielding" {
                wallet.shield().unwrap()
            } else {
                wallet.payment().unwrap()
            };
            let first_pczt = wallet.build(&first).unwrap().pczt;
            let second = if case == "mixed" {
                move_in(&wallet)
            } else {
                if matches!(case, "mixed_recipients" | "send_and_shield") {
                    first = wallet.shield().unwrap();
                    if case == "mixed_recipients" {
                        first.outputs[0].to = Receiver::Ironwood;
                    }
                }
                first.inputs[0].source = 1;
                wallet.build(&first).unwrap()
            };
            coin_request(network, vec![first_pczt, second.pczt])
        }
        "linked_tex" => {
            let pair = wallet.linked_tex(false).unwrap();
            coin_request(network, vec![pair.parent.pczt, pair.child.pczt])
        }
        case => {
            let unsigned = match case {
                "send" => paying(&|_| {}),
                // Ordinary coins paying another wallet's Quantum-Safe key: a
                // payment, reviewed as a send.
                "move_in_external" => external_send(),
                "move_in" => move_in(&wallet),
                "move_out" => move_out(&wallet),
                "shielding" => shielding(&wallet),
                "external_ironwood" => {
                    let mut payment = wallet.shield().unwrap();
                    payment.outputs[0].to = Receiver::Ironwood;
                    wallet.build(&payment).unwrap()
                }
                "external_quantum_safe" => {
                    let other = PqWallet::public_on(network, "other").unwrap();
                    let to = Receiver::PqTransparent(other.commitment(0).unwrap());
                    paying(&|payment| payment.outputs[0].to = to)
                }
                "own_quantum_safe" => {
                    let own = Output {
                        to: Receiver::PqTransparent(wallet.commitment(0).unwrap()),
                        value: None,
                        origin: Some(wallet.origin(0).unwrap()),
                    };
                    paying(&|payment| payment.outputs = vec![own.clone()])
                }
                other => panic!("unknown PQ sample {other}"),
            };
            coin_request(network, vec![unsigned.pczt])
        }
    }
}

fn review_coin_case(request: SigningRoundRequest) -> Outcome {
    let _guard = crate::lock_process_owner_for_test();
    let network = request.network();
    let _selection = install_on(network);
    run_round(
        request,
        SpendPolicy::provisional_exact(network, vizor_vault_core::SupportedConsensusBranch::Nu8),
    )
}

/// Only original child bytes cross the air gap.
pub(super) fn coin_request(network: NetworkId, children: Vec<Vec<u8>>) -> SigningRoundRequest {
    SigningRoundRequest::new(
        LogicalOperationId::new([0x83; 32]),
        network,
        account_for(network, None),
        children
            .into_iter()
            .enumerate()
            .map(|(i, bytes)| {
                SigningRoundRequestChild::new(i as u32, member(0x71 + i as u8, bytes, network))
            })
            .collect(),
    )
    .unwrap()
}

/// Version 7 ordinary rounds: an Ironwood note of the account pays a Quantum-Safe
/// address, with Ironwood change.
fn round_v7(case: &str, network: NetworkId) -> Outcome {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_on(network);
    let wallet = PqWallet::public_on(network, "").unwrap();
    let account = account_for(network, None);
    let paid = match case {
        "external_quantum_safe" => Output {
            to: Receiver::PqTransparent(
                PqWallet::public_on(network, "other")
                    .unwrap()
                    .commitment(0)
                    .unwrap(),
            ),
            value: Some(300_000),
            origin: None,
        },
        "own_quantum_safe" => Output {
            to: Receiver::PqTransparent(wallet.commitment(0).unwrap()),
            value: Some(300_000),
            origin: Some(wallet.origin(0).unwrap()),
        },
        other => panic!("unknown version 7 sample {other}"),
    };
    let payment = Payment {
        inputs: vec![],
        coins: vec![],
        outputs: vec![
            paid,
            // Change to the account's first internal Ironwood address.
            Output {
                to: wallet.shield().unwrap().outputs[0].to,
                value: None,
                origin: None,
            },
        ],
        paths: vec![],
        memo: vec![],
        note: Some(2_000_000),
        expiry_height: EXPIRY_HEIGHT,
    };
    let unsigned = wallet.build_spending_own_note(&payment).unwrap();
    let request =
        SigningRequest::new(RequestId::new([0x72; 32]), network, account, unsigned.pczt).unwrap();
    run_round(
        fixture_tests::final_one_child_round(request),
        SpendPolicy::provisional_exact(network, vizor_vault_core::SupportedConsensusBranch::Nu8),
    )
}

/// Batch and voting rows use the live producers of their adapter-contract
/// samples, which also pin those samples to the live owner.
fn adapter(case: &str, network: NetworkId) -> Outcome {
    // The voting adapter sample is Mainnet; Testnet runs the same producer on
    // the Testnet governance fixtures without pinning a second sample.
    if case == "voting" && network == NetworkId::Testnet {
        let reviews = voting_contract::testnet_voting_reviews();
        for shown in &reviews {
            assert_eq!(network_id(shown["network"].as_str().unwrap()), network);
        }
        return Outcome::Reviewed(reviews);
    }
    let (name, contract) = match case {
        "batch" => (
            "batch-review.json",
            batch_contract::batch_adapter_contract(),
        ),
        "voting" => (
            "voting-review.json",
            voting_contract::voting_adapter_contract(),
        ),
        other => panic!("unknown adapter sample {other}"),
    };
    crate::adapter_contracts::check(name, contract.clone());
    let families = match contract.get("families") {
        Some(families) => families.as_array().unwrap().clone(),
        None => vec![contract],
    };
    let reviews: Vec<Value> = families
        .iter()
        .map(|family| {
            let valid = &family["cases"][0];
            assert_eq!(valid["id"], "valid");
            valid["review"].clone()
        })
        .collect();
    for shown in &reviews {
        assert_eq!(network_id(shown["network"].as_str().unwrap()), network);
    }
    Outcome::Reviewed(reviews)
}

fn run(sample: &str, network: NetworkId) -> Outcome {
    let (kind, case) = sample.split_once(':').unwrap();
    // The retained Sapling captures are Testnet only.
    if network == NetworkId::Mainnet && (kind == "sapling_payment" || kind == "sapling_self_only") {
        return sapling_live(case, network);
    }
    match kind {
        "retained" => retained(case, network),
        "sapling_payment" => sapling("sapling-payments", case, network),
        "sapling_self_only" => sapling("sapling-self-only", case, network),
        "round_coins" => review_coin_case(build_coin_case(case, network)),
        "immediate_migration" => {
            assert_eq!(case, "native", "unknown migration sample");
            immediate_migration(network)
        }
        "payment" => payment_shape(case, network),
        "sapling_tex" => {
            assert_eq!(case, "linked", "unknown Sapling TEX sample");
            sapling_tex(network)
        }
        "sapling_quantum_safe" => sapling_quantum_safe(case, network),
        "multiple_recipients" => {
            assert_eq!(case, "4", "unknown multiple-recipient sample");
            multiple_recipients(network)
        }
        "round_v7" => round_v7(case, network),
        "adapter" => adapter(case, network),
        other => panic!("unknown sample family {other}"),
    }
}

fn zat(value: &Value) -> u64 {
    value.as_u64().unwrap()
}

fn funding_of(pool: &str) -> &'static str {
    match pool {
        "orchard" | "ironwood" => "orchard",
        "sapling" => "sapling",
        "transparent" => "transparent",
        other => panic!("unknown pool {other}"),
    }
}

fn one<T: Ord + std::fmt::Debug>(values: BTreeSet<T>, what: &str) -> T {
    assert_eq!(values.len(), 1, "expected one {what}: {values:?}");
    values.into_iter().next().unwrap()
}

/// The pools that fund a payment member: positive shielded spends and every
/// transparent input. A linked round is funded by its first member.
fn member_funding(member: &Value) -> &'static str {
    let mut pools: BTreeSet<&str> = member["inputs"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|input| zat(&input["value_zat"]) > 0)
        .map(|input| funding_of(input["pool"].as_str().unwrap()))
        .collect();
    if !member["transparent_inputs"].as_array().unwrap().is_empty() {
        pools.insert("transparent");
    }
    if !member["quantum_safe_inputs"].as_array().unwrap().is_empty() {
        pools.insert("quantum_safe");
    }
    one(pools, "funding pool")
}

/// The paid output's recipient kind and pool: an external payment first, then
/// an owned payment, then an owned return.
fn member_recipient(member: &Value, linked: bool) -> (&'static str, &'static str) {
    let outputs: Vec<&Value> = member["outputs"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|output| zat(&output["amount_zat"]) > 0)
        .collect();
    // A Quantum-Safe output is a transparent-pool output with its own receiver.
    let with_role = |role: &str| -> BTreeSet<&str> {
        outputs
            .iter()
            .filter(|output| output["role"] == role)
            .map(|output| {
                if output["receiver_kind"] == "quantum_safe" {
                    "quantum_safe"
                } else {
                    output["pool"].as_str().unwrap()
                }
            })
            .collect()
    };
    let pool = |name: &str| -> &'static str {
        match name {
            "transparent" => "transparent",
            "sapling" => "sapling",
            "orchard" => "orchard",
            "ironwood" => "ironwood",
            "quantum_safe" => "quantum_safe",
            other => panic!("unknown pool {other}"),
        }
    };
    let external = with_role("external_payment");
    if !external.is_empty() {
        let paid = pool(one(external, "external pool"));
        let recipient = match paid {
            "transparent" if linked => "tex",
            "transparent" => "transparent",
            "quantum_safe" => "quantum_safe",
            "orchard" | "ironwood" => "shielded_ua",
            other => panic!("external {other} payment is outside the matrix"),
        };
        return (recipient, paid);
    }
    let claimed = with_role("claimed_own_payment");
    if !claimed.is_empty() {
        return ("own_quantum_safe", pool(one(claimed, "claimed own pool")));
    }
    let owned = with_role("owned_external_payment");
    let owned = if owned.is_empty() {
        with_role("owned_internal")
    } else {
        owned
    };
    let paid = pool(one(owned, "owned pool"));
    match paid {
        "transparent" => ("own_transparent", paid),
        _ => ("own_shielded", paid),
    }
}

fn payment(shown: &Value) -> Derived {
    let content = &shown["content"];
    let members: Vec<&Value> = content["members"]
        .as_array()
        .unwrap()
        .iter()
        .map(|member| &member["review"])
        .collect();
    assert_eq!(zat(&shown["member_count"]), members.len() as u64);
    let linked = !content["verified_intermediates"]
        .as_array()
        .unwrap()
        .is_empty();
    let (mode, funding, (recipient, output_pool)) = if linked {
        // The final member pays the TEX script from the first member's coin.
        (
            "ordinary",
            member_funding(members[0]),
            member_recipient(members.last().unwrap(), true),
        )
    } else {
        (
            if members.len() > 1 {
                "batch"
            } else {
                "ordinary"
            },
            one(
                members.iter().map(|m| member_funding(m)).collect(),
                "funding",
            ),
            one(
                members.iter().map(|m| member_recipient(m, false)).collect(),
                "recipient",
            ),
        )
    };
    let external: u64 = content["pools"]
        .as_array()
        .unwrap()
        .iter()
        .map(|pool| zat(&pool["external_output_zat"]))
        .sum();
    assert_eq!(
        zat(&content["total_leaving_zat"]),
        external + zat(&content["fee_zat"])
    );
    Derived {
        mode,
        funding,
        recipient,
        output_pool: Some(output_pool),
        review: "payment".into(),
        total_rule: "payment_external_plus_fee",
    }
}

fn voting(shown: &Value) -> Derived {
    let content = &shown["content"];
    let members = content["members"].as_array().unwrap();
    assert_eq!(zat(&shown["member_count"]), members.len() as u64);
    assert!(content.get("fee_zat").is_none() && content.get("total_leaving_zat").is_none());
    let delegated: u64 = members
        .iter()
        .map(|member| zat(&member["review"]["delegated_amount_zat"]))
        .sum();
    assert_eq!(zat(&content["delegated_amount_zat"]), delegated);
    let hotkey = content["hotkey_address"].as_str().unwrap();
    assert!(hotkey.starts_with("u1") || hotkey.starts_with("utest1"));
    Derived {
        mode: "voting",
        // The governance validator admits only Orchard-protocol notes; the
        // delegation review names no input pool.
        funding: "orchard",
        recipient: "shielded_ua",
        output_pool: None,
        review: "voting_delegation".into(),
        total_rule: "voting_delegated_sum",
    }
}

fn derive(shown: &Value) -> Derived {
    assert_eq!(shown["schema_version"], 1);
    match shown["purpose"].as_str().unwrap() {
        "payment" => payment(shown),

        "voting_delegation" => voting(shown),
        other => panic!("unknown review purpose {other}"),
    }
}

const ROW_KEYS: [&str; 10] = [
    "id",
    "mode",
    "funding",
    "recipient",
    "output_pool",
    "shape",
    "networks",
    "sample",
    "vault",
    "known_gap",
];

/// Structure, closure over the axes and the known-gap invariant. Wallet
/// asserts its own side of each gap against its real request builder.
#[test]
fn support_matrix_rows_cover_every_cell_once() {
    let matrix = matrix();
    assert_eq!(matrix["schema"], "vizor.vault.support-matrix.v1");
    let axes = &matrix["axes"];
    let axis = |name: &str| -> BTreeSet<&str> { strings(&axes[name]).into_iter().collect() };
    let (networks, modes, fundings, recipients) = (
        axis("network"),
        axis("mode"),
        axis("funding"),
        axis("recipient"),
    );
    let rules: BTreeSet<&str> = matrix["definitions"]["total_rule"]
        .as_object()
        .unwrap()
        .keys()
        .map(String::as_str)
        .collect();
    let mut rows: BTreeMap<(&str, &str, &str, &str), Vec<&str>> = BTreeMap::new();
    let mut ids = BTreeSet::new();
    for row in matrix["rows"].as_array().unwrap() {
        let keys: BTreeSet<&str> = row
            .as_object()
            .unwrap()
            .keys()
            .map(String::as_str)
            .collect();
        assert_eq!(keys, ROW_KEYS.into_iter().collect());
        let id = row["id"].as_str().unwrap();
        assert!(ids.insert(id), "duplicate row {id}");
        let (mode, funding, recipient) = (
            row["mode"].as_str().unwrap(),
            row["funding"].as_str().unwrap(),
            row["recipient"].as_str().unwrap(),
        );
        assert!(
            modes.contains(mode) && fundings.contains(funding) && recipients.contains(recipient)
        );
        match row["output_pool"].as_str() {
            Some(pool) => assert!(
                [
                    "ironwood",
                    "orchard",
                    "sapling",
                    "transparent",
                    "quantum_safe"
                ]
                .contains(&pool)
            ),
            None => assert_eq!(mode, "voting", "{id}: only a delegation has no output pool"),
        }
        let vault = &row["vault"];
        let processes = vault["processes"].as_bool().unwrap();
        if processes {
            assert!(vault["refusal"].is_null());
            assert!(rules.contains(vault["total_rule"].as_str().unwrap()));
            assert!(vault["review"].is_string());
        } else {
            assert!(vault["review"].is_null() && vault["total_rule"].is_null());
            assert!(vault["refusal"]["status"].is_string() && vault["refusal"]["code"].is_u64());
        }
        // A gap records a disagreement; a row on which the apps agree has none.
        if !row["known_gap"].is_null() {
            let wallet = row["known_gap"]["wallet_creates"].as_bool().unwrap();
            assert_ne!(wallet, processes, "{id}: a gap must be a disagreement");
            assert!(!row["known_gap"]["reason"].as_str().unwrap().is_empty());
        }
        let listed = strings(&row["networks"]);
        assert!(!listed.is_empty());
        for network in listed {
            assert!(networks.contains(network));
            rows.entry((network, mode, funding, recipient))
                .or_default()
                .push(id);
        }
    }
    let mut unlisted: BTreeMap<(&str, &str, &str, &str), &str> = BTreeMap::new();
    for entry in matrix["unlisted"].as_array().unwrap() {
        let reason = entry["reason"].as_str().unwrap();
        for network in strings(&entry["network"]) {
            for mode in strings(&entry["mode"]) {
                for funding in strings(&entry["funding"]) {
                    for recipient in strings(&entry["recipient"]) {
                        let cell = (network, mode, funding, recipient);
                        assert!(networks.contains(network) && modes.contains(mode));
                        assert!(fundings.contains(funding) && recipients.contains(recipient));
                        assert!(unlisted.insert(cell, reason).is_none(), "{cell:?} twice");
                    }
                }
            }
        }
    }
    for &network in &networks {
        for &mode in &modes {
            for &funding in &fundings {
                for &recipient in &recipients {
                    let cell = (network, mode, funding, recipient);
                    assert!(
                        rows.contains_key(&cell) != unlisted.contains_key(&cell),
                        "{cell:?} must be a row or unlisted, not both or neither"
                    );
                }
            }
        }
    }
}

/// Every row's Vault result, through the live native review or refusal.
#[test]
fn support_matrix_rows_match_live_review_and_refusal() {
    let matrix = matrix();
    for row in matrix["rows"].as_array().unwrap() {
        let id = row["id"].as_str().unwrap();
        let vault = &row["vault"];
        for network in strings(&row["networks"]) {
            let network = network_id(network);
            match run(row["sample"].as_str().unwrap(), network) {
                Outcome::Reviewed(reviews) => {
                    assert_eq!(vault["processes"], true, "{id} on {network:?} was reviewed");
                    for shown in reviews {
                        let derived = derive(&shown);
                        assert_eq!(
                            (derived.mode, derived.funding, derived.recipient),
                            (
                                row["mode"].as_str().unwrap(),
                                row["funding"].as_str().unwrap(),
                                row["recipient"].as_str().unwrap()
                            ),
                            "{id} on {network:?}: coordinates"
                        );
                        assert_eq!(derived.review, vault["review"].as_str().unwrap(), "{id}");
                        assert_eq!(derived.output_pool, row["output_pool"].as_str(), "{id}");
                        assert_eq!(
                            derived.total_rule,
                            vault["total_rule"].as_str().unwrap(),
                            "{id}: total rule"
                        );
                    }
                }
                Outcome::Refused(status) => {
                    assert_eq!(vault["processes"], false, "{id} on {network:?}: {status:?}");
                    assert_eq!(
                        format!("{status:?}"),
                        vault["refusal"]["status"].as_str().unwrap(),
                        "{id} on {network:?}"
                    );
                    assert_eq!(status as u64, zat(&vault["refusal"]["code"]), "{id}");
                }
            }
        }
    }
}

#[test]
fn sixteen_coin_round_signs_displays_and_reassembles() {
    use qrcode::Color;
    use vizor_vault_protocol::signing_round::{
        SigningRoundResponseReassembler, SigningRoundResponseReceiveStatus,
    };
    let network = NetworkId::Testnet;
    let _guard = crate::lock_process_owner_for_test();
    let selection = select(network);
    let wallet = PqWallet::public("").unwrap();
    let mut payment = wallet.payment().unwrap();
    payment.inputs = vec![wallet.input(0).unwrap(); 16];
    let request = coin_request(network, vec![wallet.build(&payment).unwrap().pczt]);
    let policy =
        SpendPolicy::provisional_exact(network, vizor_vault_core::SupportedConsensusBranch::Nu8);
    let export = fixture_tests::public_bip39_vault(network)
        .account_export()
        .unwrap();
    let context =
        vizor_vault_core::signing_account::SigningAccountContext::from_account_export(&export)
            .unwrap();
    let pending = vizor_vault_core::signing_round_verification::prepare_request(
        &context,
        policy,
        request.clone(),
        limits(),
    )
    .unwrap();
    let begun = prepare_request(request, policy, limits()).unwrap();
    let snapshot = review(begun.review()).unwrap();
    let shown: Value = serde_json::from_slice(snapshot.review_json()).unwrap();
    assert_eq!(shown["content"]["presentation"]["action"], "send");
    assert_eq!(
        shown["content"]["members"][0]["review"]["quantum_safe_inputs"]
            .as_array()
            .unwrap()
            .len(),
        16
    );
    assert_eq!(snapshot.projected_response_geometry().fragment_count, 142);
    let binding = snapshot.review_binding();
    drop(snapshot);
    let lease = approve(begun.review(), binding, NOW_MS).unwrap().lease;
    let handle = finish(lease, selection.payload.as_slice(), NOW_MS)
        .unwrap()
        .response;
    let metadata: Value =
        serde_json::from_slice(redisplay(&handle, NOW_MS).unwrap().metadata()).unwrap();
    assert_eq!(metadata["frameCount"], 142);
    let response = {
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!("round")
        };
        let RoundSession::Responded(result) = round.as_ref() else {
            panic!("response")
        };
        SigningRoundResponse::decode_for_pending(
            result.value.response.response.canonical_response(),
            true,
        )
        .unwrap()
    };
    let mut encoder = QrFrameEncoder::for_signing_round_response(&response, 882).unwrap();
    let mut receiver = SigningRoundResponseReassembler::for_pending_untimed(true);
    let mut assembled = None;
    for i in 0..142 {
        let fragment = encoder.next_frame().unwrap();
        let qr = vizor_vault_test_host::binary_qr::render(&fragment).unwrap();
        let frame = response_frame(&handle, i).unwrap();
        let packed = frame.modules();
        assert_eq!(packed.len(), (qr.width() * qr.width()).div_ceil(8));
        for (bit, color) in qr.into_colors().into_iter().enumerate() {
            assert_eq!(
                packed[bit / 8] & (128 >> (bit % 8)) != 0,
                color == Color::Dark
            );
        }
        drop(frame);
        if let SigningRoundResponseReceiveStatus::Complete(r) =
            receiver.receive(&fragment, Duration::ZERO).unwrap()
        {
            assembled = Some(r);
        }
    }
    let assembled = assembled.unwrap();
    assert_eq!(*assembled, response);
    pending
        .verify_response(&assembled.encode().unwrap())
        .unwrap();
    terminal_cancel(begun.terminal_cancel()).unwrap();
}

#[test]
fn coin_round_adapter_contract_matches_live_owner() {
    let mut cases = vec![];
    for (name, action) in [
        ("send", "send"),
        ("batch_send", "send"),
        ("send_and_shield", "send"),
        ("move_out_send", "send"),
        ("batch_shielding", "shielding"),
        ("mixed", "send"),
        ("mixed_recipients", "send"),
        ("move_in", "move_in"),
        ("move_in_external", "send"),
        ("linked_tex", "tex_payment"),
        ("move_out", "move_out"),
        ("shielding", "shielding"),
        ("external_ironwood", "send"),
        ("external_quantum_safe", "send"),
        ("own_quantum_safe", "send"),
    ] {
        let request = if matches!(
            name,
            "shielding"
                | "batch_shielding"
                | "external_ironwood"
                | "mixed_recipients"
                | "send_and_shield"
        ) {
            // Retain only randomized Ironwood requests.
            let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../../fixtures/hash-domains-v1/adapter-contracts/coin-round-inputs")
                .join(format!("{name}.pb"));
            if !path.exists()
                && std::env::var("VAULT_WRITE_ADAPTER_CONTRACTS").as_deref() == Ok("1")
            {
                std::fs::create_dir_all(path.parent().unwrap()).unwrap();
                std::fs::write(
                    &path,
                    build_coin_case(name, NetworkId::Testnet).encode().unwrap(),
                )
                .unwrap();
            }
            SigningRoundRequest::decode(&std::fs::read(path).unwrap()).unwrap()
        } else if name == "linked_tex" {
            let pair = PqWallet::public("").unwrap().linked_tex(true).unwrap();
            coin_request(NetworkId::Testnet, vec![pair.parent.pczt, pair.child.pczt])
        } else {
            build_coin_case(name, NetworkId::Testnet)
        };
        let Outcome::Reviewed(mut shown) = review_coin_case(request) else {
            panic!("review {name}")
        };
        let review = shown.remove(0);
        assert_eq!(
            review["content"]["presentation"]["action"], action,
            "{name}"
        );
        let funding = match name {
            "mixed" | "move_out_send" => "mixed",
            "move_in" | "move_in_external" => "transparent",
            _ => "quantum_safe",
        };
        assert_eq!(
            review["content"]["presentation"]["coin_funding"], funding,
            "{name}"
        );
        if matches!(name, "move_out_send" | "mixed" | "linked_tex") {
            let members = review["content"]["members"].as_array().unwrap();
            assert_eq!(members[0]["coin_funding"], "quantum_safe", "{name}");
            assert_eq!(members[1]["coin_funding"], "transparent", "{name}");
        }
        let counts = match name {
            "move_out_send" => Some((1, 1)),
            "batch_send" => Some((4, 4)),
            "send_and_shield" => Some((2, 2)),
            "mixed" => Some((3, 3)),
            "mixed_recipients" => Some((3, 2)),
            _ => None,
        };
        let shown = &review["content"]["presentation"];
        if let Some((total, public)) = counts {
            assert_eq!(shown["recipient_count"], total, "{name}");
            assert_eq!(shown["public_recipient_count"], public, "{name}");
        } else {
            assert!(shown.get("public_recipient_count").is_none(), "{name}");
        }
        let warning = match name {
            "batch_send" | "mixed" | "move_out_send" => "batch_payment",
            "mixed_recipients" | "send_and_shield" => "batch_payment_cross_pool",
            "external_ironwood" => "shielded_recipient",
            "batch_shielding" => "shielding",
            _ if action == "send" => "payment",
            _ => action,
        };
        assert_eq!(
            review["content"]["presentation"]["coin_warning"], warning,
            "{name}"
        );
        cases
            .push(serde_json::json!({"id":name, "presentation":review["content"]["presentation"]}));
        if matches!(
            name,
            "send"
                | "batch_send"
                | "send_and_shield"
                | "move_out_send"
                | "batch_shielding"
                | "mixed"
                | "mixed_recipients"
                | "linked_tex"
                | "shielding"
                | "move_in"
                | "move_out"
                | "external_ironwood"
                | "move_in_external"
        ) {
            let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../../fixtures/hash-domains-v1/adapter-contracts")
                .join(format!("coin-{name}.json"));
            crate::adapter_contracts::check_file(&path, &serde_json::to_vec(&review).unwrap());
        }
    }
    crate::adapter_contracts::check(
        "coin-round-review.json",
        serde_json::json!({
            "schema":"vault.coin-round-adapter-contract.v1", "public_fixture":true,"normalized_fields":[], "cases":cases
        }),
    );
}

#[test]
fn finish_signs_both_coin_classes_and_linked_tex() {
    let _guard = crate::lock_process_owner_for_test();
    let network = NetworkId::Testnet;
    let selection = select(network);
    let wallet = PqWallet::public("").unwrap();
    let pair = wallet.linked_tex(true).unwrap();
    let export = fixture_tests::public_bip39_vault(network)
        .account_export()
        .unwrap();
    let context =
        vizor_vault_core::signing_account::SigningAccountContext::from_account_export(&export)
            .unwrap();
    let policy =
        SpendPolicy::provisional_exact(network, vizor_vault_core::SupportedConsensusBranch::Nu8);
    let ordinary = move_in(&wallet).pczt;
    let payment = wallet.build(&wallet.payment().unwrap()).unwrap().pczt;
    for children in [
        vec![ordinary.clone()],
        vec![payment.clone()],
        vec![payment, ordinary],
        vec![
            pair.parent.pczt.clone(),
            wallet.v5_tex_child(&pair.payment).unwrap(),
        ],
        vec![pair.parent.pczt, pair.child.pczt],
    ] {
        let request = coin_request(network, children);
        let pending = vizor_vault_core::signing_round_verification::prepare_request(
            &context,
            policy,
            request.clone(),
            limits(),
        )
        .unwrap();
        let begun = prepare_request(request, policy, limits()).unwrap();
        let binding = review(begun.review()).unwrap().review_binding();
        let lease = approve(begun.review(), binding, NOW_MS).unwrap().lease;
        let result = finish(lease, selection.payload.as_slice(), NOW_MS).unwrap();
        assert!(redisplay(&result.response, NOW_MS).is_ok());
        {
            let owner = OWNER.get().unwrap().lock().unwrap();
            let SessionState::Round(round) = &owner.state else {
                panic!("round")
            };
            let RoundSession::Responded(result) = round.as_ref() else {
                panic!("response")
            };
            pending
                .verify_response(result.value.response.response.canonical_response())
                .unwrap();
        }
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }
}

#[test]
fn coin_round_refuses_foreign_input_on_finish() {
    let _guard = crate::lock_process_owner_for_test();
    let network = NetworkId::Testnet;
    let selection = select(network);
    let wallet = PqWallet::public("").unwrap();
    let stranger = PqWallet::public("other").unwrap();
    let mut payment = stranger.payment().unwrap();
    payment.inputs[0].origin = Some(wallet.origin(0).unwrap());
    payment.outputs.truncate(1);
    payment.outputs[0].value = None;
    let request = coin_request(
        network,
        vec![
            move_in(&wallet).pczt,
            stranger.build(&payment).unwrap().pczt,
        ],
    );
    let policy =
        SpendPolicy::provisional_exact(network, vizor_vault_core::SupportedConsensusBranch::Nu8);
    let begun = prepare_request(request, policy, limits()).unwrap();
    let binding = review(begun.review()).unwrap().review_binding();
    let lease = approve(begun.review(), binding, NOW_MS).unwrap().lease;
    assert!(matches!(
        finish(lease, selection.payload.as_slice(), NOW_MS),
        Err(VaultNativeStatus::PqTransparentNotOwned)
    ));
    assert!(review(begun.review()).is_err());
}

#[test]
fn coin_round_readback_rejects_an_omitted_pool_disclosure() {
    let _guard = crate::lock_process_owner_for_test();
    let network = NetworkId::Testnet;
    let _selection = select(network);
    let policy =
        SpendPolicy::provisional_exact(network, vizor_vault_core::SupportedConsensusBranch::Nu8);
    let request = build_coin_case("send_and_shield", network);
    crate::spend_api::mutate_next_round_projection(Box::new(|actual| {
        let warning = &mut actual["content"]["presentation"]["coin_warning"];
        assert_eq!(warning, "batch_payment_cross_pool");
        *warning = serde_json::json!("batch_payment");
    }));
    assert!(matches!(
        prepare_request(request, policy, limits()),
        Err(VaultNativeStatus::BindingMismatch)
    ));
}

#[test]
fn coin_round_readback_rejects_a_reduced_public_count() {
    let _guard = crate::lock_process_owner_for_test();
    let network = NetworkId::Testnet;
    let _selection = select(network);
    let policy =
        SpendPolicy::provisional_exact(network, vizor_vault_core::SupportedConsensusBranch::Nu8);
    let request = build_coin_case("batch_send", network);
    crate::spend_api::mutate_next_round_projection(Box::new(|actual| {
        actual["content"]["presentation"]["public_recipient_count"] = serde_json::json!(1);
    }));
    assert!(matches!(
        prepare_request(request, policy, limits()),
        Err(VaultNativeStatus::BindingMismatch)
    ));
}

#[test]
fn coin_round_readback_rejects_substitution() {
    let _guard = crate::lock_process_owner_for_test();
    let network = NetworkId::Testnet;
    let _selection = select(network);
    let wallet = PqWallet::public("").unwrap();
    let request = coin_request(
        network,
        vec![wallet.build(&wallet.payment().unwrap()).unwrap().pczt],
    );
    let policy =
        SpendPolicy::provisional_exact(network, vizor_vault_core::SupportedConsensusBranch::Nu8);
    for field in [
        "receiver_kind",
        "action_index",
        "prevout_txid",
        "prevout_index",
        "value_zat",
        "commitment",
        "key_index",
        "digest",
        "extra",
        "missing_rows",
    ] {
        crate::spend_api::mutate_next_round_projection(Box::new(move |actual| {
            let member = &mut actual["content"]["members"][0]["review"];
            if field == "missing_rows" {
                member
                    .as_object_mut()
                    .unwrap()
                    .remove("quantum_safe_inputs")
                    .unwrap();
            } else {
                let row = member["quantum_safe_inputs"][0].as_object_mut().unwrap();
                if field == "extra" {
                    row.insert(field.into(), serde_json::json!(1));
                } else {
                    row.remove(field).unwrap();
                }
            }
        }));
        assert!(
            matches!(
                prepare_request(request.clone(), policy, limits()),
                Err(VaultNativeStatus::BindingMismatch)
            ),
            "{field}"
        );
    }
    for (field, replacement) in [
        ("/content/presentation/action", serde_json::json!("move_in")),
        (
            "/content/presentation/coin_funding",
            serde_json::json!("mixed"),
        ),
        ("/content/presentation/coin_funding", Value::Null),
        (
            "/content/members/0/coin_funding",
            serde_json::json!("transparent"),
        ),
        ("/content/members/0/coin_funding", Value::Null),
        (
            "/content/presentation/coin_warning",
            serde_json::json!("move"),
        ),
        ("/content/presentation/headline_zat", serde_json::json!(1)),
        (
            "/content/presentation/recipient_count",
            serde_json::json!(99),
        ),
        (
            "/content/members/0/review/quantum_safe_inputs/0/value_zat",
            serde_json::json!(1),
        ),
        (
            "/content/members/0/review/quantum_safe_inputs/0/digest",
            serde_json::json!("11".repeat(32)),
        ),
    ] {
        crate::spend_api::mutate_next_round_projection(Box::new(move |actual| {
            *actual.pointer_mut(field).unwrap() = replacement;
        }));
        assert!(
            matches!(
                prepare_request(request.clone(), policy, limits()),
                Err(VaultNativeStatus::BindingMismatch)
            ),
            "{field}"
        );
    }
}
