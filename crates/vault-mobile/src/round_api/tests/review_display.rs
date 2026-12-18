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

/// Linked TEX payments, from the typed Rust review: the TEX route shows these
/// values and derives no fee. The second pays B one zatoshi, all the rest of
/// the intermediate being B's fee; one zatoshi less is refused.
const PQ_LINKED_TEX: [&str; 2] = ["pq/linked-tex.json", "pq/linked-tex-fee-limit.json"];

fn root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/review-display")
}

/// Writes or checks the display file of one independent native review.
pub(super) fn check_referenced(path: &str, capture: &CapturedRoundReview) {
    assert!(
        REFERENCED.contains(&path),
        "unlisted review display: {path}"
    );
    let file = json!({
        "review_path": format!("independent-native-reviews/{path}"),
        "display": capture.display,
    });
    write(path, file);
}

fn check_embedded(path: &str, capture: &CapturedRoundReview) {
    assert!(EMBEDDED.contains(&path), "unlisted review display: {path}");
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
    let mut payment_output = 0u64;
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
        payment_output += if intermediates.is_empty() {
            review.external_payment_zat
        } else {
            recipients.iter().map(|output| output.amount_zat).sum()
        };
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
        "payment_output_zat": payment_output,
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

fn pq_account(network: NetworkId) -> vault_core::bonsai::PqAccount {
    let wallet = vault_test_host::pq_wallet::PqWallet::public_on(network, "").unwrap();
    let export = vault_test_host::round_fixture::account_from_seed(network, wallet.seed()).unwrap();
    let context = vault_core::AccountContext::from_account_export(&export).unwrap();
    vault_core::bonsai::PqAccount {
        account_index: context.account_index(),
        network,
        commitment: export.account_commitment,
        seed_fingerprint: *export.seed_fingerprint.as_bytes(),
        transparent_account: context.transparent_account_pubkey(),
        orchard_viewing_key: context.orchard_fvk_bytes(),
    }
}

fn linked_tex_display(review: &vault_core::bonsai::PqReview) -> Value {
    let fees = review.linked_tex().expect("typed linked TEX fees");
    let outputs = review.outputs();
    let (temporary, rest) = outputs.split_first().unwrap();
    let (recipient, own) = rest.split_last().unwrap();
    json!({
        "temporary_address": temporary.address(),
        "temporary_zat": fees.intermediate(),
        "recipient_address": recipient.address(),
        "recipient_zat": review.headline_value(),
        "transfer_fee_zat": fees.transfer_fee(),
        "payment_fee_zat": fees.payment_fee(),
        "network_fee_zat": review.fee(),
        "fee_above_standard": review.fee_above_standard(),
        "total_leaving_zat": review.total_leaving(),
        "own_payments": own
            .iter()
            .map(|output| json!({"address": output.address(), "amount_zat": output.value()}))
            .collect::<Vec<_>>(),
    })
}

#[test]
fn linked_tex_display_matches_live_owner() {
    use crate::round_api::pq_tests;
    let _guard = crate::lock_process_owner_for_test();
    let _selection = pq_tests::install_on(NetworkId::Testnet);
    let wallet = pq_tests::wallet();
    let pair = wallet.linked_tex(true).unwrap();
    let account = pq_tests::testnet_account(None);
    let intermediate = pair.payment.coins[0].value;
    let at_limit = wallet
        .tex_child(&pair.payment, pair.recipient, intermediate - 1)
        .unwrap();
    for (path, child) in [
        (PQ_LINKED_TEX[0], &pair.child.pczt),
        (PQ_LINKED_TEX[1], &at_limit.pczt),
    ] {
        let request = pair.request(NetworkId::Testnet, account, child);
        let typed = vault_core::bonsai::review(pq_account(NetworkId::Testnet), &request).unwrap();
        let display = linked_tex_display(&typed);
        let reviewed = pq_tests::review(&request).unwrap();
        let (shown, _) = reviewed.shown().unwrap();
        // The native review carries the same typed facts.
        let carried = &shown["content"]["linked_tex"];
        assert_eq!(carried["intermediate_zat"], display["temporary_zat"]);
        assert_eq!(carried["transfer_fee_zat"], display["transfer_fee_zat"]);
        assert_eq!(carried["payment_fee_zat"], display["payment_fee_zat"]);
        assert_eq!(
            crate::vault_round_terminal_cancel(reviewed.terminal_cancel.clone()),
            VaultNativeStatus::Ok
        );
        pq_tests::assert_retired();
        write(path, json!({"review": shown, "display": display}));
    }
    assert_eq!(
        linked_tex_display(
            &vault_core::bonsai::review(
                pq_account(NetworkId::Testnet),
                &pair.request(NetworkId::Testnet, account, &at_limit.pczt)
            )
            .unwrap()
        )["recipient_zat"],
        1
    );
    // B's fee may not take the whole intermediate.
    let over = wallet
        .tex_child(&pair.payment, pair.recipient, intermediate)
        .unwrap();
    let refused = pq_tests::review(&pair.request(NetworkId::Testnet, account, &over.pczt));
    assert_eq!(refused.err(), Some(VaultNativeStatus::InvalidInput));
    pq_tests::assert_retired();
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
        .chain(PQ_LINKED_TEX.iter())
        .map(|path| (*path).to_owned())
        .collect();
    expected.sort();
    assert_eq!(actual, expected);
}
