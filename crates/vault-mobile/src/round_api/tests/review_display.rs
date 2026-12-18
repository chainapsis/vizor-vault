//! Values the Flutter payment review presents, derived from the typed Rust
//! review model rather than from the JSON it projects. The Flutter decoder
//! does not recompute review topology or arithmetic; its display test compares
//! each decoded review with these files. A stale, missing or unlisted file
//! fails `cargo test -p vault-mobile`. Regenerate with
//! VAULT_WRITE_ADAPTER_CONTRACTS=1 cargo test --locked -p vault-mobile --lib round_api::tests

use super::*;
use serde_json::{Value, json};
use std::path::{Path, PathBuf};
use vault_core::signing_round_verification::{SigningMemberReview, SigningRoundReview};
use vault_core::spend::{
    AddressKind, InputAuthorization, OutputRole, ReviewPool, SpendMemoKind, SpendOutput,
};

/// Independent native reviews, by their path in that corpus.
pub(super) const REFERENCED: [&str; 10] = [
    "mixed.json",
    "owned-external.json",
    "owned-transparent.json",
    "payments/external-ironwood.json",
    "payments/owned-transparent.json",
    "payments/transparent-script-hash.json",
    "payments/transparent.json",
    "plain-t-mainnet.json",
    "sapling-consolidation.json",
    "sapling-self.json",
];

/// Cases outside that corpus carry their review in the display file.
const EMBEDDED: [&str; 5] = [
    "linked-transparent-parent.json",
    "above-standard-fee.json",
    "shield-internal.json",
    "unusual-change-index.json",
    "orchard-to-ironwood-migration.json",
];

fn root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/review-display")
}

/// The projected review carries the amounts the typed-model projection derives.
fn assert_amounts_match(path: &str, capture: &CapturedRoundReview) {
    let content = &capture.parsed["content"];
    let display = &capture.display;
    for key in ["external_outgoing_zat", "unlisted_change_zat"] {
        assert_eq!(content["presentation"][key], display[key], "{path} {key}");
    }
    let members = content["members"].as_array().unwrap();
    let rows = display["members"].as_array().unwrap();
    assert_eq!(members.len(), rows.len(), "{path}");
    for (member, row) in members.iter().zip(rows) {
        for key in [
            "destination_zat",
            "change_zat",
            "retained_zat",
            "unlisted_change_zat",
        ] {
            assert_eq!(member["amounts"][key], row[key], "{path} {key}");
        }
    }
}

/// Writes or checks the display file of one independent native review.
pub(super) fn check_referenced(path: &str, capture: &CapturedRoundReview) {
    assert!(
        REFERENCED.contains(&path),
        "unlisted review display: {path}"
    );
    assert_amounts_match(path, capture);
    let file = json!({
        "review_path": format!("independent-native-reviews/{path}"),
        "display": capture.display,
    });
    write(path, file);
}

fn check_embedded(path: &str, capture: &CapturedRoundReview) {
    assert!(EMBEDDED.contains(&path), "unlisted review display: {path}");
    assert_amounts_match(path, capture);
    let file = json!({
        "review": capture.parsed,
        "display": capture.display,
    });
    write(path, file);
}

fn write(path: &str, mut file: Value) {
    file.sort_all_objects();
    let mut bytes = serde_json::to_vec_pretty(&file).unwrap();
    bytes.push(b'\n');
    crate::adapter_contracts::check_file(&root().join(path), &bytes);
}

fn pool_name(pool: ReviewPool) -> &'static str {
    match pool {
        ReviewPool::Transparent => "transparent",
        ReviewPool::Sapling => "sapling",
        ReviewPool::Orchard => "orchard",
        ReviewPool::Ironwood => "ironwood",
        ReviewPool::QuantumSafe => "quantum_safe",
    }
}

fn role_name(role: OutputRole) -> &'static str {
    match role {
        OutputRole::ExternalPayment => "external_payment",
        OutputRole::OwnedExternalPayment => "owned_external_payment",
        OutputRole::OwnedInternal => "owned_internal",
        OutputRole::ClaimedOwnPayment => "claimed_own_payment",
    }
}

fn address_kind_name(kind: AddressKind) -> &'static str {
    match kind {
        AddressKind::Unified => "unified",
        AddressKind::Sapling => "sapling",
        AddressKind::Transparent => "transparent",
        AddressKind::Tex => "tex",
        AddressKind::QuantumSafe => "quantum_safe",
    }
}

fn memo_kind_name(kind: SpendMemoKind) -> &'static str {
    match kind {
        SpendMemoKind::None => "none",
        SpendMemoKind::Empty => "empty",
        SpendMemoKind::Text => "text",
        SpendMemoKind::Arbitrary => "arbitrary",
    }
}

fn output_row(output: &SpendOutput) -> Value {
    json!({
        "pool": pool_name(output.pool),
        "action_index": output.action_index,
        "role": role_name(output.role),
        "address_kind": address_kind_name(output.address_kind),
        "address": output.address,
        "amount_zat": output.amount_zat,
        "memo_kind": memo_kind_name(output.memo_kind),
    })
}

/// Projects the presented payment values from the approved aggregate and the
/// validator-owned member reviews.
pub(super) fn project<'a>(
    aggregate: &SigningRoundReview,
    members: impl Iterator<Item = (u32, SigningMemberReview<'a>)>,
) -> Value {
    let intermediates = aggregate.verified_intermediates();
    let is_intermediate = |ordinal: u32, output: &SpendOutput| {
        intermediates.iter().any(|link| {
            link.parent_ordinal() == ordinal
                && link.pool() == PoolId::from(output.pool)
                && link.action_index() == output.action_index
        })
    };
    let terminal = aggregate.member_change_index_reviews();
    let mut rows = Vec::new();
    let mut any_shown = false;
    let mut unlisted_change = 0u64;
    let mut internal_output = 0u64;
    let mut shielded_increase = 0u64;
    let mut has_external_payment = false;
    let mut has_payment_recipient = false;
    let mut all_shielding = true;
    let mut all_internal_move = true;
    let mut discloses_sapling_viewing = false;
    for (index, (ordinal, member)) in members.enumerate() {
        let review = member.payment().expect("payment member");
        let sapling_spends = review
            .required_signatures
            .iter()
            .any(|signature| signature.pool == ReviewPool::Sapling);
        discloses_sapling_viewing |= sapling_spends;
        // Owned zero Sapling padding is not a payment destination.
        let destinations: Vec<&SpendOutput> = review
            .outputs
            .iter()
            .filter(|output| output.role != OutputRole::OwnedInternal)
            .filter(|output| !sapling_spends || output.amount_zat > 0)
            .collect();
        let internal: Vec<&SpendOutput> = review
            .outputs
            .iter()
            .filter(|output| output.role == OutputRole::OwnedInternal && output.amount_zat > 0)
            .collect();
        let sapling_move = review
            .action_counts
            .iter()
            .any(|count| count.pool == ReviewPool::Sapling)
            && review
                .outputs
                .iter()
                .all(|output| output.role != OutputRole::ExternalPayment)
            && !destinations
                .iter()
                .any(|output| output.pool == ReviewPool::Transparent);
        let increase = review
            .pool_balances
            .iter()
            .filter(|balance| matches!(balance.pool, ReviewPool::Orchard | ReviewPool::Ironwood))
            .map(|balance| i128::from(balance.output_zat) - i128::from(balance.input_zat))
            .sum::<i128>()
            .max(0);
        let increase = u64::try_from(increase).unwrap();
        shielded_increase += increase;
        let recipients: Vec<&SpendOutput> = destinations
            .iter()
            .copied()
            .filter(|output| !is_intermediate(ordinal, output))
            .collect();
        // The rows a payment review lists: a Sapling move lists every valued
        // output, anything else its destinations.
        let shown: Vec<&SpendOutput> = if sapling_move {
            review
                .outputs
                .iter()
                .filter(|output| output.amount_zat > 0)
                .collect()
        } else {
            destinations.clone()
        };
        let paying: Vec<&SpendOutput> = destinations
            .iter()
            .copied()
            .filter(|output| {
                matches!(
                    output.role,
                    OutputRole::ExternalPayment | OutputRole::ClaimedOwnPayment
                )
            })
            .collect();
        let change: u64 = internal.iter().map(|output| output.amount_zat).sum();
        let total: u64 = review.outputs.iter().map(|output| output.amount_zat).sum();
        let destination = if !paying.is_empty() {
            paying.iter().map(|output| output.amount_zat).sum()
        } else if sapling_move || destinations.is_empty() {
            total
        } else {
            destinations.iter().map(|output| output.amount_zat).sum()
        };
        any_shown |= shown.iter().any(|output| !is_intermediate(ordinal, output));
        if !sapling_move {
            unlisted_change += internal
                .iter()
                .filter(|output| !is_intermediate(ordinal, output))
                .map(|output| output.amount_zat)
                .sum::<u64>();
        }
        has_external_payment |= recipients.iter().any(|output| {
            matches!(
                output.role,
                OutputRole::ExternalPayment | OutputRole::ClaimedOwnPayment
            )
        });
        has_payment_recipient |= sapling_spends
            && recipients
                .iter()
                .any(|output| output.pool == ReviewPool::Transparent);
        all_shielding &= !sapling_move
            && review
                .transparent_inputs
                .iter()
                .any(|input| input.value_zat > 0)
            && increase > 0
            && destinations.is_empty()
            && internal
                .iter()
                .any(|output| matches!(output.pool, ReviewPool::Orchard | ReviewPool::Ironwood));
        all_internal_move &= sapling_move || (destinations.is_empty() && !internal.is_empty());
        let kept: Vec<&SpendOutput> = if sapling_move {
            review
                .outputs
                .iter()
                .filter(|output| {
                    matches!(
                        output.role,
                        OutputRole::OwnedExternalPayment | OutputRole::OwnedInternal
                    )
                })
                .collect()
        } else {
            internal.clone()
        };
        internal_output += kept
            .iter()
            .filter(|output| !is_intermediate(ordinal, output))
            .map(|output| output.amount_zat)
            .sum::<u64>();
        let moves_between_pools = review
            .pool_balances
            .iter()
            .filter(|balance| balance.net_zat != 0)
            .count()
            > 1;
        rows.push(json!({
            "ordinal": ordinal,
            "change_index_unusual": terminal[index].unusual(),
            "fee_zat": review.fee_zat,
            "fee_above_standard": review.fee_above_standard(),
            "external_payment_zat": review.external_payment_zat,
            "external_debit_zat": review.external_debit_zat,
            "sapling_spends": sapling_spends,
            "sapling_move": sapling_move,
            "moves_between_pools": moves_between_pools,
            "orchard_to_ironwood_zat": orchard_to_ironwood(review),
            "destination_zat": destination,
            "change_zat": change,
            "retained_zat": if sapling_move { total } else { change },
            "unlisted_change_zat": if !shown.is_empty() && !sapling_move { change } else { 0 },
            "recipients": recipients.iter().map(|output| output_row(output)).collect::<Vec<_>>(),
            "internal_outputs": internal.iter().map(|output| output_row(output)).collect::<Vec<_>>(),
        }));
    }
    let has_payment_recipient = has_external_payment || has_payment_recipient;
    json!({
        "fee_zat": aggregate.fee_zat(),
        "total_leaving_zat": aggregate.total_leaving_zat(),
        "fee_above_standard": aggregate.fee_above_standard(),
        "change_index_unusual": aggregate.change_index_unusual(),
        "external_outgoing_zat": aggregate
            .pools()
            .iter()
            .map(|pool| pool.external_output_zat())
            .sum::<u64>(),
        "unlisted_change_zat": if any_shown { unlisted_change } else { 0 },
        "internal_output_zat": internal_output,
        "shielded_value_increase_zat": shielded_increase,
        "has_external_payment": has_external_payment,
        "has_payment_recipient": has_payment_recipient,
        "all_members_shielding": !rows.is_empty() && all_shielding,
        "all_members_internal_move": !rows.is_empty() && all_internal_move,
        "discloses_sapling_viewing": discloses_sapling_viewing,
        "members": rows,
    })
}

/// The single owned Ironwood destination of an Orchard-only migration, if the
/// member is one.
fn orchard_to_ironwood(review: &vault_core::spend::SpendReview) -> Option<u64> {
    let mut destinations = review.outputs.iter().filter(|output| output.amount_zat > 0);
    let destination = destinations.next()?;
    let required = review
        .inputs
        .iter()
        .filter(|input| input.authorization == InputAuthorization::Required);
    if review.transaction_version != 6
        || destinations.next().is_some()
        || destination.role != OutputRole::OwnedInternal
        || destination.pool != ReviewPool::Ironwood
        || review
            .outputs
            .iter()
            .any(|output| output.role != OutputRole::OwnedInternal)
        || review.external_payment_zat != 0
        || review.external_debit_zat != review.fee_zat
        || required.clone().next().is_none()
        || required
            .clone()
            .any(|input| input.pool != ReviewPool::Orchard || input.value_zat == 0)
        || review.inputs.iter().any(|input| {
            input.authorization == InputAuthorization::PreauthorizedDummy && input.value_zat != 0
        })
    {
        return None;
    }
    review
        .pool_balances
        .iter()
        .all(|balance| match balance.pool {
            ReviewPool::Orchard => balance.input_zat > 0 && balance.output_zat == 0,
            ReviewPool::Ironwood => {
                balance.input_zat == 0 && balance.output_zat == destination.amount_zat
            }
            ReviewPool::QuantumSafe => false,
            ReviewPool::Transparent | ReviewPool::Sapling => {
                balance.input_zat == 0 && balance.output_zat == 0
            }
        })
        .then_some(destination.amount_zat)
}

/// The linked transparent graph is the corpus case with a verified
/// intermediate, whose output Flutter excludes from payments and change.
#[test]
fn linked_transparent_parent_display_matches_live_owner() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::LinkedTransparentParent);
    let begun = prepare_request(
        fixture.request.clone(),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    assert_eq!(snapshot.verified_intermediates().len(), 1);
    let capture = capture_live_payment(&fixture.request, &snapshot);
    assert_eq!(capture.display["fee_zat"], fixture.fee_zat);
    assert_eq!(
        capture.display["total_leaving_zat"],
        fixture.total_leaving_zat
    );
    drop(snapshot);
    terminal_cancel(begun.terminal_cancel()).unwrap();
    check_embedded(EMBEDDED[0], &capture);
}

/// The strict read-back refuses a tampered display amount on the round and on
/// each member of a linked round, whose intermediate is excluded from change.
#[test]
fn linked_round_readback_refuses_tampered_amounts() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::LinkedTransparentParent);
    let begun = prepare_request(
        fixture.request.clone(),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let parsed: Value = serde_json::from_slice(snapshot.review_json()).unwrap();
    let external: u64 = snapshot
        .pools()
        .iter()
        .map(|pool| pool.external_output_zat())
        .sum();
    assert!(external > 0);
    assert_eq!(
        parsed["content"]["presentation"]["external_outgoing_zat"],
        external
    );
    // The parent's change remains; its transparent output funds the child.
    assert!(
        parsed["content"]["presentation"]["unlisted_change_zat"]
            .as_u64()
            .unwrap()
            > 0
    );
    drop(snapshot);
    terminal_cancel(begun.terminal_cancel()).unwrap();
    let mut pointers = vec![
        "/content/presentation/external_outgoing_zat".to_owned(),
        "/content/presentation/unlisted_change_zat".to_owned(),
    ];
    for member in 0..2 {
        for key in [
            "destination_zat",
            "change_zat",
            "retained_zat",
            "unlisted_change_zat",
        ] {
            pointers.push(format!("/content/members/{member}/amounts/{key}"));
        }
    }
    for pointer in pointers {
        let target = pointer.clone();
        crate::spend_api::mutate_next_round_projection(Box::new(move |actual| {
            let field = actual.pointer_mut(&target).unwrap();
            *field = json!(field.as_u64().unwrap() + 1);
        }));
        assert!(
            matches!(
                prepare_request(
                    fixture.request.clone(),
                    SpendPolicy::provisional(crate::selected_network()),
                    limits(),
                ),
                Err(VaultNativeStatus::BindingMismatch)
            ),
            "{pointer}"
        );
    }
}

const ABOVE_STANDARD_FEE_INPUT: &str = "above-standard-fee.signer.pczt";

fn above_standard_fee_input() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/independent-native-review-inputs")
        .join(ABOVE_STANDARD_FEE_INPUT)
}

/// The fee fixture builder randomizes its transaction, so the signer PCZT is
/// exported once and retained; only its review is regenerated.
#[test]
#[ignore = "writes the retained above-standard-fee payment PCZT once"]
fn export_above_standard_fee_input() {
    let path = above_standard_fee_input();
    assert!(!path.exists(), "export the retained PCZT once");
    let build = vault_test_host::fixture::build_vault_fee_fixture_for_network(
        NetworkId::Mainnet,
        vault_core::SupportedConsensusBranch::Nu6_3,
        50_000,
        0,
    )
    .unwrap();
    std::fs::write(path, build.signer_pczt).unwrap();
}

/// An ordinary payment paying more than the conventional fee, so the fee
/// warning is presented.
#[test]
fn above_standard_fee_display_matches_live_owner() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    assert_eq!(crate::selected_network(), NetworkId::Mainnet);
    let child = SigningRequest::new(
        RequestId::new([0x93; 32]),
        NetworkId::Mainnet,
        selection.account_commitment,
        std::fs::read(above_standard_fee_input()).unwrap(),
    )
    .unwrap();
    let request = final_one_child_round(child);
    let begun = prepare_request(
        request.clone(),
        SpendPolicy::provisional(NetworkId::Mainnet),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let capture = capture_live_payment(&request, &snapshot);
    assert_eq!(capture.display["fee_zat"], 50_000);
    assert_eq!(capture.display["fee_above_standard"], true);
    drop(snapshot);
    terminal_cancel(begun.terminal_cancel()).unwrap();
    check_embedded(EMBEDDED[1], &capture);
}

/// Transparent coins moved into this account's shielded pool.
#[test]
fn shield_internal_display_matches_live_owner() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::ShieldInternal);
    let begun = prepare_request(
        fixture.request.clone(),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let capture = capture_live_payment(&fixture.request, &snapshot);
    assert_eq!(capture.display["all_members_shielding"], true);
    drop(snapshot);
    terminal_cancel(begun.terminal_cancel()).unwrap();
    check_embedded(EMBEDDED[2], &capture);
}

/// The public Internal/1001 funding parent of the differing-flags pair, signed
/// alone: no child in the round consumes its change, so the unusual change
/// index warning is presented.
#[test]
fn unusual_change_index_display_matches_live_owner() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = super::install_one_time_testnet_selection();
    let linked = vault_test_host::round_fixture::differing_flags_request();
    assert_eq!(linked.network(), NetworkId::Testnet);
    let request = final_one_child_round(linked.children()[0].request().clone());
    let begun = prepare_request(
        request.clone(),
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let capture = capture_live_payment(&request, &snapshot);
    assert_eq!(capture.display["change_index_unusual"], true);
    assert_eq!(capture.display["members"][0]["change_index_unusual"], true);
    drop(snapshot);
    terminal_cancel(begun.terminal_cancel()).unwrap();
    check_embedded(EMBEDDED[3], &capture);
}

/// The retained Immediate migration capture: three Orchard notes of the public
/// account moved to its own Ironwood address.
#[test]
fn orchard_to_ironwood_migration_display_matches_live_owner() {
    use vault_test_host::native_immediate_corpus::NativeImmediateCase;
    let case = NativeImmediateCase::MainnetThree;
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    assert_eq!(crate::selected_network(), case.network());
    let request = SigningRoundRequest::decode(case.request_bytes()).unwrap();
    let begun = prepare_request(
        request.clone(),
        SpendPolicy::provisional(case.network()),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    let capture = capture_live_payment(&request, &snapshot);
    assert_eq!(capture.display["fee_zat"], case.fee_zat());
    assert_eq!(
        capture.display["members"][0]["orchard_to_ironwood_zat"],
        case.migrated_zat()
    );
    drop(snapshot);
    terminal_cancel(begun.terminal_cancel()).unwrap();
    check_embedded(EMBEDDED[4], &capture);
}

const COIN_LINKED_TEX: [&str; 2] = ["coin/linked-tex.json", "coin/linked-tex-fee-limit.json"];

#[test]
fn linked_tex_display_matches_live_owner() {
    use crate::round_api::pq_tests;
    let _guard = crate::lock_process_owner_for_test();
    let network = NetworkId::Testnet;
    let _selection = pq_tests::install_on(network);
    let wallet = pq_tests::wallet();
    let pair = wallet.linked_tex(true).unwrap();
    let intermediate = pair.payment.coins[0].value;
    let at_limit = wallet
        .tex_child(&pair.payment, pair.recipient, intermediate - 1)
        .unwrap();
    let request = |child: &Vec<u8>| {
        support_matrix::coin_request(network, vec![pair.parent.pczt.clone(), child.clone()])
    };
    let policy =
        || SpendPolicy::provisional_exact(network, vault_core::SupportedConsensusBranch::Nu8);
    for (path, child) in [
        (COIN_LINKED_TEX[0], &pair.child.pczt),
        (COIN_LINKED_TEX[1], &at_limit.pczt),
    ] {
        let request = request(child);
        let begun = prepare_request(request.clone(), policy(), limits()).unwrap();
        let snapshot = review(begun.review()).unwrap();
        let capture = capture_live_payment(&request, &snapshot);
        let shown = capture.parsed;
        let typed = capture.display;
        let a = &typed["members"][0];
        let b = &typed["members"][1];
        let destination = &b["recipients"][0];
        assert_eq!(
            destination["amount_zat"].as_u64().unwrap() + b["fee_zat"].as_u64().unwrap(),
            intermediate
        );
        let display = json!({
            "temporary_address": shown["content"]["members"][0]["review"]["outputs"][0]["address"],
            "temporary_zat": intermediate,
            "recipient_address": destination["address"],
            "recipient_zat": destination["amount_zat"],
            "vault_funds_zat": intermediate + a["fee_zat"].as_u64().unwrap(),
            "transfer_fee_zat": a["fee_zat"],
            "payment_fee_zat": b["fee_zat"],
            "network_fee_zat": typed["fee_zat"],
            "fee_above_standard": typed["fee_above_standard"],
            "total_leaving_zat": typed["total_leaving_zat"],
            "own_payments": [{"address":a["recipients"][0]["address"], "amount_zat":a["recipients"][0]["amount_zat"]}],
        });
        assert_eq!(
            shown["content"]["presentation"]["vault_funds_zat"],
            display["vault_funds_zat"]
        );
        write(path, json!({"review": shown, "display": display}));
        drop(snapshot);
        terminal_cancel(begun.terminal_cancel()).unwrap();
    }
    // The strict read-back refuses tampered, missing or unexpected funds.
    for value in [Some(json!(1)), None] {
        crate::spend_api::mutate_next_round_projection(Box::new(move |actual| {
            let shown = actual["content"]["presentation"].as_object_mut().unwrap();
            shown.remove("vault_funds_zat").unwrap();
            if let Some(value) = value {
                shown.insert("vault_funds_zat".into(), value);
            }
        }));
        assert!(matches!(
            prepare_request(request(&pair.child.pczt), policy(), limits()),
            Err(VaultNativeStatus::BindingMismatch)
        ));
    }
    let over = wallet
        .tex_child(&pair.payment, pair.recipient, intermediate)
        .unwrap();
    assert!(prepare_request(request(&over.pczt), policy(), limits()).is_err());
}

#[test]
fn review_display_directory_lists_only_generated_cases() {
    let root = root();
    let mut actual = Vec::new();
    let mut pending = vec![root.clone()];
    while let Some(directory) = pending.pop() {
        for entry in std::fs::read_dir(&directory).unwrap() {
            let path = entry.unwrap().path();
            if path.is_dir() {
                pending.push(path);
            } else {
                actual.push(
                    path.strip_prefix(&root)
                        .unwrap()
                        .to_string_lossy()
                        .replace('\\', "/"),
                );
            }
        }
    }
    actual.sort();
    let mut expected: Vec<String> = REFERENCED
        .iter()
        .chain(EMBEDDED.iter())
        .chain(COIN_LINKED_TEX.iter())
        .map(|path| (*path).to_owned())
        .collect();
    expected.sort();
    assert_eq!(actual, expected);
}
