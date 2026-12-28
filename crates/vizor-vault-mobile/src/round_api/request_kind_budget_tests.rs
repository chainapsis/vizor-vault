//! Every kind of round request Vault accepts, packed through the product ABI
//! until the first limit stops it, stays within every review budget.
//!
//! Each kind repeats one unit, its largest admissible transaction or the one
//! with the most fixed review per PCZT byte, until one more would not form a
//! request (bytes) or would pass a count limit of the round: members,
//! aggregate signatures, Quantum-Safe inputs or intermediates. Whatever stops
//! it, the review has to fit the absolute budgets. Raising a count limit
//! packs more, so this gate fails if the larger round would overflow a
//! review budget. Requests the bytes stop must also stay within the
//! expansion factors the review budgets are derived from.

use super::fixture_tests::install_base_selection;
use super::*;
use vizor_vault_core::{
    SupportedConsensusBranch, round_validation, signing_round_verification::SigningRoundLimits,
};
use vizor_vault_protocol::{
    QrFrameEncoder, RequestId, SigningRequest, logical_manifest::LogicalOperationId,
    signing_limits, signing_round::SigningRoundRequestChild,
};
use vizor_vault_test_host::{
    payment_fixture::{Payment, build_payment, build_tex_payment},
    pq_wallet::{Output, PqWallet, Receiver},
    sapling_signing_measurement::{Destination, build_public_nu7_notes},
};

/// The members one packing step adds, and the round counts they use.
pub(super) struct Unit {
    pub(super) pczts: Vec<Vec<u8>>,
    pub(super) signatures: usize,
    pub(super) quantum_safe_inputs: usize,
    pub(super) intermediates: usize,
}

impl Unit {
    fn one(pczt: Vec<u8>, signatures: usize) -> Self {
        Self {
            pczts: vec![pczt],
            signatures,
            quantum_safe_inputs: 0,
            intermediates: 0,
        }
    }
}

/// The limit that stopped a packing.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Stop {
    /// One more unit would not form a request: the envelope or the PCZT
    /// budget.
    Bytes,
    Members,
    Signatures,
    QuantumSafeInputs,
    Intermediates,
}

pub(super) fn target(branch: SupportedConsensusBranch) -> u32 {
    let network = crate::selected_network();
    let height = match branch {
        SupportedConsensusBranch::Nu7 => {
            vizor_vault_test_host::fixture::synthetic_nu7_target_height
        }
        SupportedConsensusBranch::Nu8 => {
            vizor_vault_test_host::fixture::synthetic_nu8_target_height
        }
        SupportedConsensusBranch::Nu6_3 => {
            vizor_vault_test_host::fixture::synthetic_nu6_3_target_height
        }
    };
    height(network).unwrap()
}

/// Adds units until one more would not form a request or would pass a count
/// limit of the round.
pub(super) fn pack(
    account: AccountCommitment,
    mut unit: impl FnMut(usize) -> Unit,
) -> (SigningRoundRequest, Stop) {
    let network = crate::selected_network();
    let operation = LogicalOperationId::new([0x9e; 32]);
    let mut children: Vec<SigningRoundRequestChild> = Vec::new();
    let (mut signatures, mut quantum_safe, mut intermediates) = (0, 0, 0);
    let stop = loop {
        let next = unit(children.len());
        if children.len() + next.pczts.len() > signing_limits::MEMBERS {
            break Stop::Members;
        }
        if signatures + next.signatures > signing_limits::SIGNATURES {
            break Stop::Signatures;
        }
        if quantum_safe + next.quantum_safe_inputs > signing_limits::MAX_PQ_INPUTS {
            break Stop::QuantumSafeInputs;
        }
        if intermediates + next.intermediates > signing_limits::MAX_INTERMEDIATES {
            break Stop::Intermediates;
        }
        let mut grown = children.clone();
        for pczt in next.pczts {
            let ordinal = grown.len();
            let mut id = [0; 32];
            id[..8].copy_from_slice(&(ordinal as u64 + 1).to_le_bytes());
            let Ok(child) = SigningRequest::new(RequestId::new(id), network, account, pczt) else {
                panic!("a unit's PCZT exceeds the PCZT limit")
            };
            grown.push(SigningRoundRequestChild::new(ordinal as u32, child));
        }
        if SigningRoundRequest::new(operation, network, account, grown.clone()).is_err() {
            break Stop::Bytes;
        }
        children = grown;
        signatures += next.signatures;
        quantum_safe += next.quantum_safe_inputs;
        intermediates += next.intermediates;
    };
    assert!(!children.is_empty(), "one unit forms a request");
    let request = SigningRoundRequest::new(operation, network, account, children).unwrap();
    (request, stop)
}

fn product_begin() -> RoundScanHandle {
    let result = crate::vault_custody_round_scan_begin();
    assert_eq!(result.status, VaultNativeStatus::Ok);
    RoundScanHandle(result.scan)
}

/// Feeds the request as the Wallet's Desktop profile sends it.
pub(super) fn feed(scan: &RoundScanHandle, request: &SigningRoundRequest) {
    let mut encoder = QrFrameEncoder::for_signing_round_request(request, 882).unwrap();
    let count = encoder.fragment_count();
    for index in 0..count {
        let result = scan_frame(scan, &encoder.next_frame().unwrap()).unwrap();
        assert_eq!(
            matches!(result.status, RoundScanFrameStatus::RequestReady { .. }),
            index + 1 == count
        );
    }
}

/// The review bytes of one packed request.
#[derive(Debug)]
pub(super) struct Measured {
    pub(super) members: usize,
    pub(super) pczt: usize,
    pub(super) round_json: usize,
    pub(super) protobuf: usize,
    pub(super) largest_member_pczt: usize,
    pub(super) largest_member_protobuf: usize,
    pub(super) largest_member_json: usize,
    pub(super) most_member_json_per_byte: f64,
    pub(super) most_member_protobuf_per_byte: f64,
}

/// Scans `request` through the product ABI, requires its review within every
/// budget and measures it.
pub(super) fn expect_review(
    selection: &fixture_tests::InstalledSelection,
    branch: Option<SupportedConsensusBranch>,
    request: &SigningRoundRequest,
    name: &str,
) -> Measured {
    let pczts: Vec<usize> = request
        .children()
        .iter()
        .map(|child| child.request().pczt().len())
        .collect();
    let scan = product_begin();
    feed(&scan, request);
    let hidden = camera_stopped(&scan).unwrap().hidden;
    let outcome = acknowledge_hidden(&hidden);
    let Ok(RoundHiddenOutcome::Reviewed(begun)) = outcome else {
        panic!("{name}: {:?}", outcome.err())
    };
    let snapshot = review(begun.review()).unwrap();
    let json = &snapshot.data.as_ref().unwrap().review_json;
    let round_json = json.len();
    // Each member's envelope, as `MEMBER_JSON_BYTES` bounds it.
    let shown: serde_json::Value = serde_json::from_slice(json).unwrap();
    let member_json: Vec<usize> = shown["content"]["members"]
        .as_array()
        .unwrap()
        .iter()
        .map(|member| serde_json::to_vec(member).unwrap().len())
        .collect();
    assert_eq!(member_json.len(), pczts.len(), "{name}");
    drop(snapshot);
    terminal_cancel(begun.terminal_cancel()).unwrap();

    // Vault's own member reviews of the same request.
    let identity = selection.material.process_viewing_identity().unwrap();
    let prepare = |branch| {
        round_validation::prepare(
            identity.signing_account(),
            SpendPolicy::provisional_exact(crate::selected_network(), branch),
            request.clone(),
            SigningRoundLimits::for_signing_request().unwrap(),
        )
    };
    let prepared = match branch {
        Some(branch) => prepare(branch).unwrap_or_else(|error| panic!("{name}: {error:?}")),
        // The branch the product admission chose.
        None => [
            SupportedConsensusBranch::Nu6_3,
            SupportedConsensusBranch::Nu7,
            SupportedConsensusBranch::Nu8,
        ]
        .into_iter()
        .find_map(|branch| prepare(branch).ok())
        .unwrap_or_else(|| panic!("{name}: no branch prepares")),
    };
    let mut measured = Measured {
        members: pczts.len(),
        pczt: pczts.iter().sum(),
        round_json,
        protobuf: 0,
        largest_member_pczt: pczts.iter().copied().max().unwrap(),
        largest_member_protobuf: 0,
        largest_member_json: 0,
        most_member_json_per_byte: 0.0,
        most_member_protobuf_per_byte: 0.0,
    };
    for (((_, member), &pczt), &json) in prepared.members().zip(&pczts).zip(&member_json) {
        let protobuf = member.canonical_review_bytes().unwrap().len();
        if let Some(spend) = member.as_payment() {
            assert_eq!(
                spend.review().resource_usage.review_protobuf_bytes as usize,
                protobuf
            );
        }
        measured.protobuf += protobuf;
        measured.largest_member_protobuf = measured.largest_member_protobuf.max(protobuf);
        measured.most_member_protobuf_per_byte = measured
            .most_member_protobuf_per_byte
            .max(protobuf as f64 / pczt as f64);
        measured.largest_member_json = measured.largest_member_json.max(json);
        measured.most_member_json_per_byte = measured
            .most_member_json_per_byte
            .max(json as f64 / pczt as f64);
    }
    println!(
        "{name}: {} members, {} PCZT bytes, round JSON {} ({:.3}/B), PROTOBUF {} ({:.3}/B), \
         largest member PCZT {} PROTOBUF {} JSON {}, most per member byte JSON {:.3} PROTOBUF {:.3}",
        measured.members,
        measured.pczt,
        measured.round_json,
        measured.round_json as f64 / measured.pczt as f64,
        measured.protobuf,
        measured.protobuf as f64 / measured.pczt as f64,
        measured.largest_member_pczt,
        measured.largest_member_protobuf,
        measured.largest_member_json,
        measured.most_member_json_per_byte,
        measured.most_member_protobuf_per_byte,
    );
    assert!(
        measured.round_json <= signing_limits::REVIEW_JSON_BYTES,
        "{name}"
    );
    assert!(
        measured.largest_member_protobuf <= signing_limits::MAX_REVIEW_PROTOBUF_BYTES,
        "{name}"
    );
    assert!(
        measured.largest_member_json <= signing_limits::MEMBER_JSON_BYTES,
        "{name}"
    );
    measured
}

/// An ordinary payment unit at `branch`, taking inputs and recipients after
/// the earlier units'.
pub(super) fn payment(branch: SupportedConsensusBranch, shape: Payment, n: usize) -> Unit {
    let inputs = shape
        .orchard_notes
        .max(shape.ironwood_notes)
        .max(shape.coins);
    let recipients = shape.recipients + shape.transparent_recipients;
    let shape = Payment {
        first_input: n * inputs,
        first_recipient: n * recipients,
        ephemeral: shape.ephemeral.map(|(_, value)| (n as u32, value)),
        ..shape
    }
    .funded();
    let built = build_payment(crate::selected_network(), target(branch), shape).unwrap();
    Unit::one(
        built.signer_pczt,
        shape.orchard_notes + shape.ironwood_notes + shape.coins,
    )
}

/// A TEX payment funded by an ordinary payment: two members, one
/// intermediate.
fn ordinary_tex(branch: SupportedConsensusBranch, n: usize) -> Unit {
    let network = crate::selected_network();
    let parent = Payment {
        ironwood_notes: 1,
        change: 1,
        ephemeral: Some((n as u32, 500_000)),
        first_input: n,
        ..Payment::default()
    }
    .funded();
    let parent = build_payment(network, target(branch), parent).unwrap();
    let ephemeral = parent.ephemeral.as_ref().unwrap();
    let child = build_tex_payment(network, target(branch), ephemeral, [4; 20]).unwrap();
    Unit {
        pczts: vec![parent.signer_pczt, child.signer_pczt],
        signatures: 2,
        quantum_safe_inputs: 0,
        intermediates: 1,
    }
}

/// A TEX payment funded by a Quantum-Safe coin: two members, one
/// intermediate, one Quantum-Safe input.
fn quantum_safe_tex(wallet: &PqWallet, n: usize) -> Unit {
    let pair = wallet
        .linked_tex_from(n as u32 + 1, 9 + n as u32, false, 1)
        .unwrap();
    Unit {
        pczts: vec![pair.parent.pczt, pair.child.pczt],
        signatures: 2,
        quantum_safe_inputs: 1,
        intermediates: 1,
    }
}

/// One payment of `coins` Quantum-Safe coins from funding transaction `n`.
fn quantum_safe_coins(wallet: &PqWallet, coins: usize, n: usize) -> Unit {
    let mut payment = wallet.payment().unwrap();
    let mut input = wallet.input(0).unwrap();
    input.source = n as u32 + 1;
    payment.inputs = vec![input; coins];
    Unit {
        pczts: vec![wallet.build(&payment).unwrap().pczt],
        signatures: coins,
        quantum_safe_inputs: coins,
        intermediates: 0,
    }
}

/// Ordinary coins moved to a Quantum-Safe key: the account's own first key,
/// or another wallet's. No Quantum-Safe input, so no Quantum-Safe limit.
fn quantum_safe_move_in(wallet: &PqWallet, coins: usize, external: bool, n: usize) -> Unit {
    let mut payment = wallet.move_in(0).unwrap();
    payment.coins = (0..coins)
        .map(|i| wallet.coin(0, (n * coins + i) as u32).unwrap())
        .collect();
    if external {
        let other = PqWallet::public_on(crate::selected_network(), "other").unwrap();
        payment.outputs = vec![Output {
            to: Receiver::PqTransparent(other.commitment(0).unwrap()),
            value: None,
            origin: None,
        }];
    }
    Unit::one(wallet.build(&payment).unwrap().pczt, coins)
}

/// Sapling notes from `spends` public notes to `destination`, with the
/// builder's owned Sapling padding.
fn sapling(spends: usize, destination: Destination, n: usize) -> Unit {
    let pczt = build_public_nu7_notes(
        crate::selected_network(),
        n * spends..(n + 1) * spends,
        destination,
    )
    .unwrap()
    .serialize()
    .unwrap();
    Unit::one(
        vizor_vault_test_host::fixture::signer_view_bytes(&pczt).unwrap(),
        spends,
    )
}

fn measure_kind(
    name: &str,
    branch: SupportedConsensusBranch,
    unit: impl FnMut(usize) -> Unit,
) -> (Measured, Stop) {
    let selection = install_base_selection();
    let (request, stop) = pack(selection.account_commitment, unit);
    let name = format!("{name} [stopped by {stop:?}]");
    (
        expect_review(&selection, Some(branch), &request, &name),
        stop,
    )
}

/// The largest `count` up to `most` whose unit Vault admits as one
/// transaction: within the per-transaction counts and the PCZT limit.
fn largest(most: usize, unit: impl Fn(usize) -> Unit) -> usize {
    let selection = install_base_selection();
    let identity = selection.material.process_viewing_identity().unwrap();
    let network = crate::selected_network();
    (1..=most)
        .rev()
        .find(|&count| {
            let built = unit(count);
            let [pczt] = built.pczts.as_slice() else {
                panic!("one member")
            };
            SigningRequest::new(
                RequestId::new([0x31; 32]),
                network,
                selection.account_commitment,
                pczt.clone(),
            )
            .ok()
            .is_some_and(|request| {
                identity
                    .signing_account()
                    .validate_member(
                        SpendPolicy::provisional_exact(network, SupportedConsensusBranch::Nu7),
                        &request,
                        vizor_vault_core::spend::SpendScope::Single,
                    )
                    .is_ok()
            })
        })
        .unwrap()
}

/// Requires the request's review per PCZT byte within the factors the review
/// budgets are derived from.
fn within_factors(name: &str, measured: &Measured) {
    let (json, json_den) = signing_limits::REVIEW_JSON_PER_PCZT_BYTE;
    let (protobuf, protobuf_den) = signing_limits::REVIEW_PROTOBUF_PER_PCZT_BYTE;
    assert!(
        measured.round_json * json_den <= measured.pczt * json,
        "{name}: round review JSON per PCZT byte over {json}/{json_den}"
    );
    assert!(
        measured.protobuf * protobuf_den <= measured.pczt * protobuf,
        "{name}: review PROTOBUF per PCZT byte over {protobuf}/{protobuf_den}"
    );
}

/// Packs one kind and requires its review within the absolute budgets, and
/// within the expansion factors when the bytes stopped it.
fn gate(name: &str, branch: SupportedConsensusBranch, unit: impl FnMut(usize) -> Unit) {
    let (measured, stop) = measure_kind(name, branch, unit);
    if stop == Stop::Bytes {
        within_factors(name, &measured);
    }
}

fn send(shape: Payment) -> impl Fn(usize) -> Unit {
    move |n| payment(SupportedConsensusBranch::Nu7, shape, n)
}

fn ordinary_sends(pool: &str, counts: impl Fn(usize) -> (usize, usize)) {
    let _guard = crate::lock_process_owner_for_test();
    let from = |notes| {
        let (orchard_notes, ironwood_notes) = counts(notes);
        send(Payment {
            orchard_notes,
            ironwood_notes,
            recipients: 1,
            change: 1,
            ..Payment::default()
        })
    };
    let most = largest(signing_limits::MAX_ACTIONS_PER_POOL, |k| from(k)(0));
    for notes in [1, 8, 32, most] {
        gate(
            &format!("send from {notes} notes per pool ({pool})"),
            SupportedConsensusBranch::Nu7,
            from(notes),
        );
    }
}

#[test]
fn ordinary_sends_with_the_most_spends_fit_every_review_budget() {
    ordinary_sends("both", |n| (n, n));
}

#[test]
fn orchard_only_sends_fit_every_review_budget() {
    ordinary_sends("Orchard", |n| (n, 0));
}

#[test]
fn ironwood_only_sends_fit_every_review_budget() {
    ordinary_sends("Ironwood", |n| (0, n));
}

#[test]
fn sends_to_many_recipients_and_memos_fit_every_review_budget() {
    let _guard = crate::lock_process_owner_for_test();
    use SupportedConsensusBranch::Nu7;
    let to = |recipients: usize, change: usize, memo: usize| Payment {
        ironwood_notes: 1,
        recipients,
        change,
        recipient_memo_bytes: memo,
        ..Payment::default()
    };
    // The smallest transactions carry the most fixed review per byte; a
    // Gift Card group of the largest one-note size is the other end.
    for (recipients, change) in [(1, 1), (1, 2), (1, 3), (1, 4), (60, 4)] {
        gate(
            &format!("send to {recipients} recipients + {change} change"),
            Nu7,
            send(to(recipients, change, 0)),
        );
    }
    let memos = largest(signing_limits::MAX_ACTIONS_PER_POOL, |k| {
        send(to(k, 1, 512))(0)
    });
    for recipients in [1, 10, memos] {
        gate(
            &format!("send to {recipients} recipients with 512-byte memos"),
            Nu7,
            send(to(recipients, 1, 512)),
        );
    }
    gate(
        "send to a P2PKH address",
        Nu7,
        send(Payment {
            ironwood_notes: 1,
            transparent_recipients: 1,
            change: 1,
            ..Payment::default()
        }),
    );
}

#[test]
fn shielding_and_migration_fit_every_review_budget() {
    let _guard = crate::lock_process_owner_for_test();
    use SupportedConsensusBranch::Nu7;
    let shield = |coins| Payment {
        coins,
        change: 1,
        ..Payment::default()
    };
    // Every Orchard note to the account's own Ironwood address.
    let migrate = |notes| Payment {
        orchard_notes: notes,
        change: 1,
        ..Payment::default()
    };
    let most = signing_limits::MAX_ACTIONS_PER_POOL;
    let coins = largest(most, |k| send(shield(k))(0));
    let notes = largest(most, |k| send(migrate(k))(0));
    for coins in [1, 16, coins] {
        gate(&format!("shield {coins} coins"), Nu7, send(shield(coins)));
    }
    for notes in [1, 17, notes] {
        gate(
            &format!("migrate {notes} Orchard notes"),
            Nu7,
            send(migrate(notes)),
        );
    }
    // A coin with no shielded part at all: to another wallet's P2PKH address
    // or back to the account's own, without Ironwood change.
    for transparent_recipients in [0, 1] {
        gate(
            &format!("{transparent_recipients} P2PKH payment from a coin, transparent change"),
            Nu7,
            send(Payment {
                coins: 1,
                transparent_recipients,
                transparent_change: true,
                ..Payment::default()
            }),
        );
    }
}

/// The retained Immediate migration capture of 17 Orchard notes has the
/// same review per PCZT byte as the synthetic migration above.
#[test]
fn the_retained_migration_capture_reviews_like_the_synthetic_one() {
    let _guard = crate::lock_process_owner_for_test();
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(
        "../../fixtures/hash-domains-v1/native-immediate-producer/main-immediate-17/request.pb",
    );
    let request = SigningRoundRequest::decode(&std::fs::read(path).unwrap()).unwrap();
    let selection = install_base_selection();
    expect_review(
        &selection,
        None,
        &request,
        "retained migration of 17 Orchard notes",
    );
}

fn sapling_sends(destination: Destination) {
    let _guard = crate::lock_process_owner_for_test();
    let most = largest(signing_limits::MAX_ACTIONS_PER_POOL, |k| {
        sapling(k, destination, 0)
    });
    for spends in [1, 2, 16, most] {
        gate(
            &format!("Sapling {spends} notes to {destination:?}"),
            SupportedConsensusBranch::Nu7,
            move |n| sapling(spends, destination, n),
        );
    }
}

#[test]
fn sapling_funded_sends_fit_every_review_budget() {
    sapling_sends(Destination::Sapling);
}

#[test]
fn sapling_to_external_ironwood_fits_every_review_budget() {
    sapling_sends(Destination::ExternalIronwood);
}

#[test]
fn sapling_to_transparent_fits_every_review_budget() {
    sapling_sends(Destination::Transparent);
}

#[test]
fn sapling_to_owned_transparent_fits_every_review_budget() {
    sapling_sends(Destination::OwnedTransparent);
}

#[test]
fn linked_tex_rounds_fit_every_review_budget() {
    let _guard = crate::lock_process_owner_for_test();
    use SupportedConsensusBranch::{Nu7, Nu8};
    gate("linked TEX from an Ironwood note", Nu7, |n| {
        ordinary_tex(Nu7, n)
    });
    let wallet = PqWallet::public_on(crate::selected_network(), "").unwrap();
    gate("linked TEX from a Quantum-Safe coin", Nu8, |n| {
        quantum_safe_tex(&wallet, n)
    });
}

fn coin_payment(coins: usize) {
    let _guard = crate::lock_process_owner_for_test();
    let wallet = PqWallet::public_on(crate::selected_network(), "").unwrap();
    gate(
        &format!("Quantum-Safe payments of {coins} coins"),
        SupportedConsensusBranch::Nu8,
        |n| quantum_safe_coins(&wallet, coins, n),
    );
}

fn coin_move_in(coins: usize, external: bool) {
    let _guard = crate::lock_process_owner_for_test();
    let wallet = PqWallet::public_on(crate::selected_network(), "").unwrap();
    gate(
        &format!("move-in of {coins} coins, external {external}"),
        SupportedConsensusBranch::Nu8,
        |n| quantum_safe_move_in(&wallet, coins, external, n),
    );
}

#[test]
fn quantum_safe_coin_members_fit_every_review_budget() {
    coin_payment(signing_limits::MAX_PQ_INPUTS);
}

#[test]
fn single_coin_payment_fits_every_review_budget() {
    coin_payment(1);
}

#[test]
fn four_coin_payment_fits_every_review_budget() {
    coin_payment(4);
}

#[test]
fn internal_move_in_of_1_fits_every_review_budget() {
    coin_move_in(1, false);
}

#[test]
fn external_move_in_of_1_fits_every_review_budget() {
    coin_move_in(1, true);
}

#[test]
fn internal_move_in_of_2_fits_every_review_budget() {
    coin_move_in(2, false);
}

#[test]
fn external_move_in_of_2_fits_every_review_budget() {
    coin_move_in(2, true);
}

#[test]
fn internal_move_in_of_16_fits_every_review_budget() {
    coin_move_in(16, false);
}

#[test]
fn external_move_in_of_16_fits_every_review_budget() {
    coin_move_in(16, true);
}

#[test]
fn mixed_rounds_fit_every_review_budget() {
    let _guard = crate::lock_process_owner_for_test();
    use SupportedConsensusBranch::{Nu7, Nu8};
    // The send that expands most among those the bytes stop.
    let small = Payment {
        ironwood_notes: 1,
        recipients: 1,
        change: 2,
        ..Payment::default()
    };
    // Every ordinary kind in turn, each unit the smallest of its kind.
    let mut turn = 0;
    gate("mixed NU7 round", Nu7, |n| {
        turn += 1;
        match turn % 6 {
            0 => payment(Nu7, small, n),
            1 => payment(
                Nu7,
                Payment {
                    coins: 1,
                    change: 1,
                    ..Payment::default()
                },
                n,
            ),
            2 => payment(
                Nu7,
                Payment {
                    orchard_notes: 1,
                    change: 1,
                    ..Payment::default()
                },
                n,
            ),
            3 => sapling(1, Destination::ExternalIronwood, n),
            4 => ordinary_tex(Nu7, n),
            _ => payment(
                Nu7,
                Payment {
                    ironwood_notes: 1,
                    transparent_recipients: 1,
                    change: 1,
                    ..Payment::default()
                },
                n,
            ),
        }
    });
    // Every Quantum-Safe input in the members that expand most, then the
    // most expanding ordinary sends up to the members or the bytes.
    let wallet = PqWallet::public_on(crate::selected_network(), "").unwrap();
    let mut coins = 0;
    gate(
        "mixed NU8 round: Quantum-Safe coins, then sends",
        Nu8,
        |n| {
            if coins < signing_limits::MAX_PQ_INPUTS {
                coins += 1;
                quantum_safe_coins(&wallet, 1, n)
            } else {
                payment(Nu8, small, n)
            }
        },
    );
    let mut pairs = 0;
    gate("mixed NU8 round: Quantum-Safe TEX, then sends", Nu8, |n| {
        if pairs < signing_limits::MAX_PQ_INPUTS {
            pairs += 1;
            quantum_safe_tex(&wallet, n)
        } else {
            payment(Nu8, small, n)
        }
    });
}

/// A round of one purpose: a payment beside a voting delegation is refused
/// before review.
#[test]
fn a_round_mixing_payment_and_voting_is_refused() {
    use crate::test_governance::recoverable;
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let voting = recoverable::request(&recoverable::FIXTURES[0]);
    let payment = payment(
        SupportedConsensusBranch::Nu7,
        Payment {
            ironwood_notes: 1,
            recipients: 1,
            change: 1,
            ..Payment::default()
        },
        0,
    );
    let network = crate::selected_network();
    let mut children = vec![voting.children()[0].clone()];
    children.push(SigningRoundRequestChild::new(
        1,
        SigningRequest::new(
            RequestId::new([0x77; 32]),
            network,
            selection.account_commitment,
            payment.pczts.into_iter().next().unwrap(),
        )
        .unwrap(),
    ));
    let request = SigningRoundRequest::new(
        voting.operation_id(),
        network,
        selection.account_commitment,
        children,
    )
    .unwrap();
    let scan = product_begin();
    feed(&scan, &request);
    let hidden = camera_stopped(&scan).unwrap().hidden;
    assert!(acknowledge_hidden(&hidden).is_err());
}

/// Voting delegations are retained producer captures: at most two members
/// of one governance round, not enough to pack a request. A delegation
/// PCZT has a fixed size, so the 64-member round is extrapolated from one
/// member and from two.
#[test]
fn voting_rounds_fit_every_review_budget() {
    use crate::test_governance::recoverable;
    let _guard = crate::lock_process_owner_for_test();
    let mut rows = Vec::new();
    for index in [0, 1, 2, 3] {
        let source = &recoverable::FIXTURES[index];
        let request = recoverable::request(source);
        assert_eq!(request.network(), NetworkId::Mainnet);
        let selection = install_base_selection();
        let measured = expect_review(
            &selection,
            None,
            &request,
            &format!("voting capture {index}"),
        );
        rows.push(measured);
    }
    // The ten-note capture: two members of five notes, the most a member
    // carries, against the five-note capture's one.
    let (one, two) = (&rows[1], &rows[3]);
    assert_eq!((one.members, two.members), (1, 2));
    let member_json = two.round_json - one.round_json;
    let member_protobuf = two.protobuf - one.protobuf;
    let members = signing_limits::MEMBERS;
    let extrapolated = Measured {
        members,
        pczt: two.largest_member_pczt * members,
        round_json: one.round_json + member_json * (members - 1),
        protobuf: one.protobuf + member_protobuf * (members - 1),
        largest_member_pczt: two.largest_member_pczt,
        largest_member_protobuf: two.largest_member_protobuf,
        largest_member_json: 0,
        most_member_json_per_byte: 0.0,
        most_member_protobuf_per_byte: two.most_member_protobuf_per_byte,
    };
    println!(
        "voting extrapolated to {members} members: {} PCZT bytes, round JSON {} ({:.3}/B), PROTOBUF {} ({:.3}/B)",
        extrapolated.pczt,
        extrapolated.round_json,
        extrapolated.round_json as f64 / extrapolated.pczt as f64,
        extrapolated.protobuf,
        extrapolated.protobuf as f64 / extrapolated.pczt as f64,
    );
    assert!(extrapolated.round_json <= signing_limits::REVIEW_JSON_BYTES);
    within_factors("voting extrapolated", &extrapolated);
}

#[test]
fn pq16_round_plays_every_primary_frame() {
    let _guard = crate::lock_process_owner_for_test();
    let wallet = PqWallet::public_on(crate::selected_network(), "").unwrap();
    let selection = install_base_selection();
    let (request, _) = pack(selection.account_commitment, |n| {
        quantum_safe_coins(&wallet, 16, n)
    });
    let begun = prepare_request(
        request,
        SpendPolicy::provisional_exact(crate::selected_network(), SupportedConsensusBranch::Nu8),
        SigningRoundLimits::for_signing_request().unwrap(),
    )
    .unwrap();
    let binding = review(begun.review()).unwrap().review_binding();
    let lease = approve(begun.review(), binding, NOW_MS).unwrap().lease;
    let start = std::time::Instant::now();
    let signed = finish(lease, &selection.payload, NOW_MS).unwrap();
    eprintln!("finish_us={}", start.elapsed().as_micros());
    let metadata = redisplay(&signed.response, NOW_MS).unwrap();
    let value: serde_json::Value = serde_json::from_slice(metadata.metadata()).unwrap();
    let count = value["frameCount"].as_u64().unwrap() as usize;
    assert_eq!(count, 142);
    drop(metadata);
    let start = std::time::Instant::now();
    for i in 0..count {
        assert_eq!(response_frame(&signed.response, i).unwrap().index(), i);
    }
    eprintln!("frames={} cycle_us={}", count, start.elapsed().as_micros());
    terminal_cancel(begun.terminal_cancel()).unwrap();
}
