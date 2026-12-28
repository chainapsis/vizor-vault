//! Public synthetic round member measurements. Stop at validation and
//! projection: request, review and response geometry of ordinary payments,
//! and the producer's shape check and compact view bound on every kind of
//! member a round accepts. Signing and the packed-request budgets go through
//! the vizor-vault-mobile gate tests.
use vizor_vault_core::{
    SupportedConsensusBranch, round_validation,
    round_validation::recompute_candidate_review,
    signing_account::SigningAccountContext,
    signing_round_verification::{SigningRoundLimits, SigningRoundPrepareError},
    spend::{
        CompactSignerView, OutputRole, ReviewItemRule, SpendError, SpendPolicy, SpendScope,
        SpendShape, VarintBytes,
    },
};
use vizor_vault_protocol::{
    Error, NetworkId, QrFrameEncoder, RequestId, SigningRequest,
    logical_manifest::LogicalOperationId,
    signing_limits,
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};
use vizor_vault_store::native_vault::VaultDraft;
use vizor_vault_test_host::{
    fixture::{
        SYNTHETIC_SENDER_SEED, build_multiple_recipient_vault_fixture_for_seed_and_network,
        signer_view_bytes, synthetic_nu7_target_height,
    },
    payment_fixture::{
        BuiltPayment, Payment, attach_spend_derivations, build_payment, build_tex_payment,
        without_account_fvks,
    },
    pq_wallet::{COIN_VALUE, Output, Payment as QuantumSafePayment, PqWallet, Receiver},
    round_fixture,
    sapling_signing_measurement::{Destination, build_public_nu7_notes},
};

const NETWORK: NetworkId = NetworkId::Testnet;
const CHANGE: usize = 4;
/// The Wallet's Mobile request profile: up to 256 data QRs at 420 bytes each.
const MOBILE_FRAGMENT_BYTES: usize = 420;
const WIDE_FRAGMENT_BYTES: usize = 882;

fn account_on(network: NetworkId) -> SigningAccountContext {
    static ACCOUNTS: [std::sync::OnceLock<SigningAccountContext>; 2] =
        [const { std::sync::OnceLock::new() }; 2];
    ACCOUNTS[network as usize - 1]
        .get_or_init(|| {
            let mut words = [0; 24];
            words[23] = 102;
            let material = VaultDraft::restore_for_network(&words, network)
                .unwrap()
                .complete_restore()
                .unwrap();
            SigningAccountContext::from_account_export(&material.account_export().unwrap()).unwrap()
        })
        .clone()
}

fn account() -> SigningAccountContext {
    account_on(NETWORK)
}

/// A payment of `recipients` recipients and four change outputs from
/// `notes` notes of one pool.
fn split_payment(orchard: bool, notes: usize, recipients: usize) -> std::sync::Arc<BuiltPayment> {
    type Shapes = std::collections::HashMap<(bool, usize, usize), std::sync::Arc<BuiltPayment>>;
    static PAYMENTS: std::sync::LazyLock<std::sync::Mutex<Shapes>> =
        std::sync::LazyLock::new(Default::default);
    let key = (orchard, notes, recipients);
    if let Some(payment) = PAYMENTS.lock().unwrap().get(&key) {
        return payment.clone();
    }
    let shape = Payment {
        orchard_notes: if orchard { notes } else { 0 },
        ironwood_notes: if orchard { 0 } else { notes },
        recipients,
        change: CHANGE,
        ..Payment::default()
    }
    .funded();
    let built = build_payment(
        NETWORK,
        synthetic_nu7_target_height(NETWORK).unwrap(),
        shape,
    )
    .unwrap();
    PAYMENTS
        .lock()
        .unwrap()
        .entry(key)
        .or_insert_with(|| std::sync::Arc::new(built))
        .clone()
}

fn request(account: &SigningAccountContext, pczt: Vec<u8>) -> Result<SigningRoundRequest, Error> {
    let commitment = account.account_export().account_commitment;
    let network = account.account_export().network;
    let child = SigningRequest::new(RequestId::new([0x91; 32]), network, commitment, pczt)?;
    SigningRoundRequest::new(
        LogicalOperationId::new([0x92; 32]),
        network,
        commitment,
        vec![SigningRoundRequestChild::new(0, child)],
    )
}

fn frames(request: &SigningRoundRequest, piece: usize) -> Option<usize> {
    QrFrameEncoder::for_signing_round_request(request, piece)
        .map(|encoder| encoder.fragment_count())
        .ok()
}

fn limits(review_bytes: usize) -> SigningRoundLimits {
    SigningRoundLimits::new(
        signing_limits::MEMBERS,
        signing_limits::FACTS,
        signing_limits::SIGNATURES,
        review_bytes,
        signing_limits::MEMBERS,
    )
    .unwrap()
}

/// Prepares the payment under the product policy and prints its geometry.
fn measure(
    account: &SigningAccountContext,
    orchard: bool,
    notes: usize,
    recipients: usize,
) -> (std::sync::Arc<BuiltPayment>, SigningRoundRequest) {
    let built = split_payment(orchard, notes, recipients);
    let request = request(account, built.signer_pczt.clone()).unwrap();
    let envelope = request.encode_sensitive().unwrap().len();
    let mobile = frames(&request, MOBILE_FRAGMENT_BYTES);
    let wide = frames(&request, WIDE_FRAGMENT_BYTES).unwrap();
    let prepared = round_validation::prepare(
        account,
        SpendPolicy::provisional_exact(NETWORK, SupportedConsensusBranch::Nu7),
        request.clone(),
        limits(signing_limits::ACCOUNTED_REVIEW_BYTES),
    )
    .unwrap();
    let (_, member) = prepared.members().next().unwrap();
    let spend = member.as_payment().unwrap();
    let review = spend.review();
    let json = round_fixture::review_json(review, member.review_hash().as_bytes()).unwrap();
    let projection = prepared.response_projection(WIDE_FRAGMENT_BYTES).unwrap();
    // The smallest accepted accounting budget over the same verified member.
    let members: Vec<_> = prepared.members().collect();
    let check = |bytes| recompute_candidate_review(&request, &members, &limits(bytes));
    let (mut low, mut high) = (1, signing_limits::ACCOUNTED_REVIEW_BYTES);
    while low < high {
        let middle = low + (high - low) / 2;
        match check(middle) {
            Ok(_) => high = middle,
            Err(SigningRoundPrepareError::ResourceLimit) => low = middle + 1,
            Err(_) => panic!("unexpected review error"),
        }
    }
    println!(
        "orchard funding {orchard} notes={notes} recipients={recipients} orchard={} \
         ironwood={} compact={} envelope={envelope} frames420={mobile:?} frames882={wide} \
         review_protobuf={} member_json={} signatures={} response={} response_frames={} \
         core_budget={low}",
        built.orchard_actions,
        built.ironwood_actions,
        built.signer_pczt.len(),
        review.resource_usage.review_protobuf_bytes,
        json.len(),
        member.required_signatures().len(),
        projection.canonical_bytes(),
        projection.fragment_count(),
    );
    let paid = review
        .outputs
        .iter()
        .filter(|output| output.role == OutputRole::ExternalPayment);
    assert_eq!(paid.count(), recipients);
    assert!(
        review.resource_usage.review_protobuf_bytes as usize
            <= signing_limits::MAX_REVIEW_PROTOBUF_BYTES
    );
    assert!(json.len() <= signing_limits::MEMBER_JSON_BYTES);
    (built, request)
}

#[test]
fn the_largest_one_note_transaction_fits_every_per_transaction_limit() {
    let account = account();
    // Ironwood funding shares the recipients' actions; Orchard funding adds
    // two Orchard actions, which count against the review items of both pools.
    let ironwood = signing_limits::MAX_ACTIONS_PER_POOL - CHANGE;
    let orchard = signing_limits::MAX_REVIEW_ITEMS / 2 - 2 - CHANGE;
    for (from_orchard, recipients) in [(false, ironwood), (true, orchard)] {
        let (built, request) = measure(&account, from_orchard, 1, recipients);
        assert!(built.signer_pczt.len() <= vizor_vault_protocol::MAX_PCZT_BYTES);
        assert!(frames(&request, MOBILE_FRAGMENT_BYTES).is_some());
    }
}

#[test]
fn multi_note_payments_fit_the_review_limits() {
    let account = account();
    for notes in [16, 50] {
        measure(&account, false, notes, 50);
    }
    measure(&account, true, 8, 50);
}

#[test]
fn a_round_packed_to_the_request_bytes_fits_the_round_review() {
    let account = account();
    let commitment = account.account_export().account_commitment;
    let mut first_recipient = 0;
    let children = [60, 60, 40]
        .into_iter()
        .enumerate()
        .map(|(index, recipients)| {
            let shape = Payment {
                ironwood_notes: 1,
                recipients,
                change: CHANGE,
                first_recipient,
                first_input: index,
                ..Payment::default()
            }
            .funded();
            first_recipient += recipients;
            let built = build_payment(
                NETWORK,
                synthetic_nu7_target_height(NETWORK).unwrap(),
                shape,
            )
            .unwrap();
            let child = SigningRequest::new(
                RequestId::new([0xa0 + index as u8; 32]),
                NETWORK,
                commitment,
                built.signer_pczt,
            )
            .unwrap();
            SigningRoundRequestChild::new(index as u32, child)
        })
        .collect();
    let request = SigningRoundRequest::new(
        LogicalOperationId::new([0xaf; 32]),
        NETWORK,
        commitment,
        children,
    )
    .unwrap();
    let pczt_bytes: usize = request
        .children()
        .iter()
        .map(|c| c.request().pczt().len())
        .sum();
    let prepared = round_validation::prepare(
        &account,
        SpendPolicy::provisional_exact(NETWORK, SupportedConsensusBranch::Nu7),
        request,
        limits(signing_limits::ACCOUNTED_REVIEW_BYTES),
    )
    .unwrap();
    let members: Vec<usize> = prepared
        .members()
        .map(|(_, member)| {
            let spend = member.as_payment().unwrap();
            round_fixture::review_json(spend.review(), member.review_hash().as_bytes())
                .unwrap()
                .len()
        })
        .collect();
    let review: usize = members.iter().sum();
    println!(
        "160 recipients in 3 transactions: {pczt_bytes} PCZT bytes, member review JSON \
         {members:?}, {review} in all"
    );
    assert!(
        members
            .iter()
            .all(|&bytes| bytes <= signing_limits::MEMBER_JSON_BYTES)
    );
    // The round review limit holds a request packed to its bytes.
    assert!(review < signing_limits::REVIEW_JSON_BYTES);
}

/// One member as its producer plans it, and its PCZT.
struct Planned {
    name: String,
    network: NetworkId,
    branch: SupportedConsensusBranch,
    pczt: Vec<u8>,
    shape: SpendShape,
    view: CompactSignerView,
}

/// ZIP 317 transparent logical actions of version 5 or 6 transparent parts.
fn transparent_actions(inputs: usize, scripts: impl Iterator<Item = usize>) -> usize {
    // A P2PKH output serializes to 34 bytes: value, script length, script.
    let outputs: usize = scripts.map(|script| 8 + 1 + script).sum();
    inputs.max(outputs.div_ceil(34))
}

/// What a version 5 or 6 producer chose for a payment, beyond its counts.
#[derive(Clone, Copy, Default)]
struct Plan {
    /// Orchard, Ironwood and Sapling notes spent.
    notes: usize,
    /// The value of each.
    note_zat: u64,
    /// Those of the external Orchard scope.
    orchard_notes: usize,
    memo_bytes: usize,
    /// Transparent outputs with a key derivation of the account.
    own_transparent_outputs: usize,
    /// Every signed spend carries its ZIP 32 key path.
    key_paths: bool,
}

/// The shape and compact view a version 5 or 6 producer knows once it has
/// built `pczt`: its counts, padding included, the amounts, coins and user
/// addresses it put there, and its plan.
fn planned_v6(name: String, network: NetworkId, pczt: Vec<u8>, plan: Plan) -> Planned {
    let pczt = without_account_fvks(&pczt);
    let parsed = pczt::Pczt::parse(&pczt).unwrap();
    let orchard = parsed.orchard().actions().iter();
    let actions: Vec<_> = orchard.chain(parsed.ironwood().actions()).collect();
    let transparent = parsed.transparent();
    let sapling = parsed.sapling();
    let shape = SpendShape {
        orchard_actions: parsed.orchard().actions().len(),
        ironwood_actions: parsed.ironwood().actions().len(),
        sapling_spends: sapling.spends().len(),
        sapling_outputs: sapling.outputs().len(),
        transparent_inputs: transparent.inputs().len(),
        transparent_outputs: transparent.outputs().len(),
        transparent_actions: transparent_actions(
            transparent.inputs().len(),
            transparent
                .outputs()
                .iter()
                .map(|o| o.script_pubkey().len()),
        ),
        required_signatures: plan.notes + transparent.inputs().len(),
        ..SpendShape::default()
    };
    let addresses = actions
        .iter()
        .map(|action| action.output().user_address())
        .chain(sapling.outputs().iter().map(|o| o.user_address()))
        .chain(transparent.outputs().iter().map(|o| o.user_address()));
    // Every other spend is a dummy of no value.
    let dummies = actions.len() + sapling.spends().len() - plan.notes;
    let amounts = std::iter::repeat_n(plan.note_zat, plan.notes)
        .chain(std::iter::repeat_n(0, dummies))
        .chain(actions.iter().map(|a| a.output().value().unwrap()))
        .chain(sapling.outputs().iter().map(|o| o.value().unwrap()))
        .chain(transparent.inputs().iter().map(|i| *i.value()))
        .chain(transparent.outputs().iter().map(|o| *o.value()));
    let view = CompactSignerView {
        actions: actions.len(),
        recoverable_outputs: actions.len() - plan.orchard_notes,
        signed_spends: plan.notes,
        spend_key_paths_cleared: !plan.key_paths,
        user_address_bytes: addresses.flatten().map(String::len).sum(),
        memo_bytes: plan.memo_bytes,
        sapling_spends: sapling.spends().len(),
        sapling_outputs: sapling.outputs().len(),
        transparent_inputs: transparent.inputs().len(),
        transparent_outputs: transparent.outputs().len(),
        external_outputs: transparent.outputs().len() - plan.own_transparent_outputs,
        amounts: VarintBytes::of(amounts),
        coin_output_indices: VarintBytes::of(
            transparent
                .inputs()
                .iter()
                .map(|i| u64::from(*i.prevout_index())),
        ),
        ..CompactSignerView::default()
    };
    Planned {
        name,
        network,
        branch: SupportedConsensusBranch::Nu7,
        pczt,
        shape,
        view,
    }
}

/// Builds a payment and what its producer plans.
fn planned_payment(network: NetworkId, name: String, shape: Payment) -> (Planned, BuiltPayment) {
    let target = synthetic_nu7_target_height(network).unwrap();
    let built = build_payment(network, target, shape).unwrap();
    let plan = Plan {
        notes: shape.orchard_notes + shape.ironwood_notes,
        note_zat: shape.input_zat,
        orchard_notes: if shape.internal_orchard_notes {
            0
        } else {
            shape.orchard_notes
        },
        own_transparent_outputs: usize::from(shape.transparent_change)
            + usize::from(shape.ephemeral.is_some()),
        memo_bytes: shape.recipients * shape.recipient_memo_bytes,
        key_paths: shape.spend_derivations,
    };
    let planned = planned_v6(name, network, built.signer_pczt.clone(), plan);
    (planned, built)
}

/// Every kind of version 5 and 6 member: shielded sends from either pool or
/// both, many recipients and memos, P2PKH payments, shielding, migration,
/// both steps of a TEX payment and Sapling-funded sends with their padding.
/// `widest` gives each the widest amounts and coin output indices, and the key
/// path of every spend, which leaves room for fewer Orchard and Sapling notes.
fn ordinary_members(network: NetworkId, widest: bool) -> Vec<Planned> {
    let target = synthetic_nu7_target_height(network).unwrap();
    let (most_notes, most_sapling) = if widest { (54, 46) } else { (56, 48) };
    let mut planned = Vec::new();
    let mut add = |name: String, shape: Payment| {
        let shape = if widest {
            shape.widest()
        } else {
            shape.funded()
        };
        let (member, built) = planned_payment(network, name, shape);
        planned.push(member);
        built
    };
    for notes in [1usize, 8, 32, most_notes] {
        for (orchard, ironwood) in [
            (notes, 0),
            (0, notes),
            (notes.div_ceil(2), notes.div_ceil(2)),
        ] {
            add(
                format!("send from {orchard} Orchard + {ironwood} Ironwood notes"),
                Payment {
                    orchard_notes: orchard,
                    ironwood_notes: ironwood,
                    recipients: 1,
                    change: 1,
                    ..Payment::default()
                },
            );
        }
    }
    // The zero-value output beside an internal note is recoverable.
    for notes in [1, 8, most_notes] {
        add(
            format!("send from {notes} internal Orchard notes"),
            Payment {
                orchard_notes: notes,
                internal_orchard_notes: true,
                recipients: 1,
                change: 1,
                ..Payment::default()
            },
        );
    }
    for (recipients, change, memo) in [
        (1, 1, 0),
        (1, 4, 0),
        (50, 4, 0),
        (60, 4, 0),
        (1, 1, 512),
        (50, 1, 512),
        (50, 1, 20),
    ] {
        add(
            format!("send to {recipients} + {change} change, memo {memo}"),
            Payment {
                ironwood_notes: 1,
                recipients,
                change,
                recipient_memo_bytes: memo,
                ..Payment::default()
            },
        );
    }
    for (coins, recipients, transparent_change) in
        [(1, 1, false), (1, 0, true), (1, 1, true), (64, 0, false)]
    {
        add(
            format!("{coins} coins to {recipients} P2PKH, transparent change {transparent_change}"),
            Payment {
                coins,
                transparent_recipients: recipients,
                change: usize::from(!transparent_change),
                transparent_change,
                ..Payment::default()
            },
        );
    }
    for notes in [1, 17, most_notes] {
        add(
            format!("migrate {notes} Orchard notes"),
            Payment {
                orchard_notes: notes,
                change: 1,
                ..Payment::default()
            },
        );
    }
    let parent = add(
        "TEX funding step".into(),
        Payment {
            ironwood_notes: 1,
            change: 1,
            ephemeral: Some((0, 500_000)),
            ..Payment::default()
        },
    );
    let child =
        build_tex_payment(network, target, parent.ephemeral.as_ref().unwrap(), [4; 20]).unwrap();
    planned.push(planned_v6(
        "TEX payment step".into(),
        network,
        child.signer_pczt,
        Plan::default(),
    ));
    for destination in [
        Destination::ExternalIronwood,
        Destination::Ironwood,
        Destination::Transparent,
        Destination::OwnedTransparent,
        Destination::Sapling,
    ] {
        for spends in [1, 2, 16, most_sapling] {
            let mut pczt = build_public_nu7_notes(network, 0..spends, destination).unwrap();
            if widest {
                pczt = attach_spend_derivations(network, pczt).unwrap();
            }
            let pczt = pczt.serialize().unwrap();
            planned.push(planned_v6(
                format!("Sapling {spends} notes to {destination:?}"),
                network,
                signer_view_bytes(&pczt).unwrap(),
                Plan {
                    notes: spends,
                    note_zat: 1_000_000,
                    own_transparent_outputs: usize::from(
                        destination == Destination::OwnedTransparent,
                    ),
                    key_paths: widest,
                    ..Plan::default()
                },
            ));
        }
    }
    planned
}

/// The shape and view of a version 7 payment, from what its wallet chose and
/// the fee, before adding the external Ironwood user address.
fn planned_v7(payment: &QuantumSafePayment, fee: u64) -> (SpendShape, CompactSignerView) {
    let (coins, quantum_safe) = (payment.coins.len(), payment.inputs.len());
    let notes = usize::from(payment.note.is_some());
    let spent: Vec<u64> = (payment
        .coins
        .iter()
        .map(|c| c.claimed_value.unwrap_or(c.value)))
    .chain(
        payment
            .inputs
            .iter()
            .map(|i| i.claimed_value.unwrap_or(COIN_VALUE)),
    )
    .chain(payment.note)
    .collect();
    let paid: u64 = payment.outputs.iter().filter_map(|o| o.value).sum();
    let rest = spent.iter().sum::<u64>() - paid - fee;
    let values = payment.outputs.iter().map(|o| o.value.unwrap_or(rest));
    let count = |is: fn(&Receiver) -> bool| payment.outputs.iter().filter(|o| is(&o.to)).count();
    let shielded = count(|to| matches!(to, Receiver::Ironwood | Receiver::IronwoodAddress(_)));
    let quantum_safe_outputs = count(|to| matches!(to, Receiver::PqTransparent(_)));
    let transparent_outputs = payment.outputs.len() - shielded - quantum_safe_outputs;
    let outputs = transparent_outputs + quantum_safe_outputs;
    // One bundle of two actions, whose other spends and outputs are zero.
    let ironwood_actions = if notes + shielded > 0 { 2 } else { 0 };
    let padding = 2 * ironwood_actions - notes - shielded;
    let shape = SpendShape {
        ironwood_actions,
        transparent_inputs: coins,
        quantum_safe_inputs: quantum_safe,
        transparent_outputs,
        quantum_safe_outputs,
        transparent_actions: (coins + quantum_safe).max(outputs),
        required_signatures: coins + quantum_safe + notes,
        review_items: ReviewItemRule::Version7 {
            valued_ironwood_outputs: shielded,
        },
        ..SpendShape::default()
    };
    let view = CompactSignerView {
        version_7_actions: ironwood_actions,
        signed_spends: notes,
        spend_key_paths_cleared: true,
        transparent_inputs: coins,
        quantum_safe_inputs: quantum_safe,
        transparent_outputs,
        quantum_safe_outputs,
        external_outputs: outputs
            - payment
                .outputs
                .iter()
                .filter(|o| o.origin.is_some())
                .count(),
        amounts: VarintBytes::of(
            (spent.iter().copied())
                .chain(values)
                .chain(std::iter::repeat_n(0, padding)),
        ),
        // The funding transactions are small, so an index the wallet did not
        // claim takes one byte.
        coin_output_indices: VarintBytes::of(
            (payment.coins.iter().map(|c| c.claimed_outpoint))
                .chain(payment.inputs.iter().map(|i| i.claimed_outpoint))
                .map(|outpoint| outpoint.map_or(1, |(_, index)| index.into())),
        ),
        ..CompactSignerView::default()
    };
    (shape, view)
}

/// Version 7 members the Quantum-Safe wallet builds: payments of its coins,
/// move-in of ordinary coins and both steps of a Quantum-Safe TEX payment.
/// Their counts come from the plan.
fn quantum_safe_members(network: NetworkId) -> Vec<Planned> {
    let wallet = PqWallet::public_on(network, "").unwrap();
    let other = PqWallet::public_on(network, "other").unwrap();
    let mut planned = Vec::new();
    let v7 = |name: String, pczt: Vec<u8>, shape: SpendShape, view: CompactSignerView| Planned {
        name,
        network,
        branch: SupportedConsensusBranch::Nu8,
        pczt,
        shape,
        view,
    };
    let built = |name: String, payment: &QuantumSafePayment| {
        let unsigned = if payment.note.is_some() {
            wallet.build_spending_own_note(payment)
        } else {
            wallet.build(payment)
        }
        .unwrap();
        let (shape, mut view) = planned_v7(payment, unsigned.fee);
        if payment
            .outputs
            .iter()
            .any(|o| matches!(o.to, Receiver::Ironwood))
        {
            view.user_address_bytes = wallet.ironwood_recipient().unwrap().len();
        }
        v7(name, unsigned.pczt, shape, view)
    };
    for coins in [1, 4, 16] {
        let mut payment = wallet.payment().unwrap();
        payment.inputs = vec![wallet.input(0).unwrap(); coins];
        // To a P2PKH address, change to the spent Quantum-Safe key.
        planned.push(built(
            format!("Quantum-Safe payment of {coins} coins"),
            &payment,
        ));
        for external in [false, true] {
            let mut payment = wallet.move_in(coins as u32).unwrap();
            if external {
                payment.outputs = vec![Output {
                    to: Receiver::PqTransparent(other.commitment(0).unwrap()),
                    value: None,
                    origin: None,
                }];
            }
            planned.push(built(
                format!("move-in of {coins} coins, external {external}"),
                &payment,
            ));
        }
    }
    // Coins shielded to the wallet, alone or beside other outputs. The wide
    // coins take the longest amounts and output indices.
    let shielded = || wallet.shield().unwrap().outputs.remove(0);
    let own_quantum_safe = Output {
        to: Receiver::PqTransparent(wallet.commitment(0).unwrap()),
        value: Some(300_000),
        origin: Some(wallet.origin(0).unwrap()),
    };
    let p2pkh = Output {
        to: Receiver::P2pkh,
        value: Some(300_000),
        origin: None,
    };
    let external = Output {
        to: Receiver::Ironwood,
        value: None,
        origin: None,
    };
    let coin = wallet.input(0).unwrap();
    let wide = |output_index: u32| -> Vec<_> {
        (0..16u8)
            .map(|index| {
                let mut coin = coin.clone();
                coin.claimed_outpoint = Some(([index + 1; 32], output_index));
                coin.claimed_value = Some(if index < 3 { 1 << 49 } else { 1 << 44 });
                coin
            })
            .collect()
    };
    // An index of 2^21 or more needs a funding transaction over 18 MB.
    let (widest_real, widest) = (wide((1 << 21) - 1), wide(u32::MAX - 1));
    for (name, inputs, outputs) in [
        ("shield 1 coin", vec![coin.clone(); 1], vec![shielded()]),
        ("shield 16 coins", vec![coin.clone(); 16], vec![shielded()]),
        (
            "shield 16 wide coins",
            widest_real.clone(),
            vec![shielded()],
        ),
        ("shield 16 widest coins", widest.clone(), vec![shielded()]),
        (
            "16 coins to Ironwood, Quantum-Safe change",
            vec![coin.clone(); 16],
            vec![own_quantum_safe.clone(), external.clone()],
        ),
        (
            "16 wide coins to Ironwood, Quantum-Safe change",
            widest_real,
            vec![own_quantum_safe.clone(), external.clone()],
        ),
        (
            "15 widest coins to Ironwood, Quantum-Safe change",
            widest[..15].to_vec(),
            vec![own_quantum_safe.clone(), external],
        ),
        (
            "16 coins to P2PKH, Ironwood change",
            vec![coin.clone(); 16],
            vec![p2pkh.clone(), shielded()],
        ),
        (
            "16 coins to P2PKH, Quantum-Safe and Ironwood change",
            vec![coin.clone(); 16],
            vec![p2pkh, own_quantum_safe, shielded()],
        ),
    ] {
        let mut payment = wallet.shield().unwrap();
        payment.inputs = inputs;
        payment.outputs = outputs;
        planned.push(built(name.into(), &payment));
    }
    // One Ironwood note to a Quantum-Safe address, change back to Ironwood.
    let mut payment = wallet.payment().unwrap();
    payment.inputs.clear();
    payment.note = Some(2_000_000);
    payment.outputs = vec![
        Output {
            to: Receiver::PqTransparent(other.commitment(0).unwrap()),
            value: Some(300_000),
            origin: None,
        },
        wallet.shield().unwrap().outputs.remove(0),
    ];
    planned.push(built(
        "Ironwood note to a Quantum-Safe address".into(),
        &payment,
    ));
    // P2PKH and TEX address lengths.
    const P2PKH_ADDRESS: usize = 35;
    const TEX_ADDRESS: usize = 44;
    let pair = wallet.linked_tex(false).unwrap();
    planned.push(v7(
        "Quantum-Safe TEX funding step".into(),
        pair.parent.pczt,
        SpendShape {
            quantum_safe_inputs: 1,
            transparent_outputs: 1,
            transparent_actions: 1,
            required_signatures: 1,
            review_items: ReviewItemRule::Version7 {
                valued_ironwood_outputs: 0,
            },
            ..SpendShape::default()
        },
        CompactSignerView {
            quantum_safe_inputs: 1,
            transparent_outputs: 1,
            user_address_bytes: P2PKH_ADDRESS,
            ..CompactSignerView::default()
        },
    ));
    planned.push(v7(
        "Quantum-Safe TEX payment step".into(),
        pair.child.pczt,
        SpendShape {
            transparent_inputs: 1,
            transparent_outputs: 1,
            transparent_actions: 1,
            required_signatures: 1,
            review_items: ReviewItemRule::Version7 {
                valued_ironwood_outputs: 0,
            },
            ..SpendShape::default()
        },
        CompactSignerView {
            transparent_inputs: 1,
            transparent_outputs: 1,
            user_address_bytes: TEX_ADDRESS,
            ..CompactSignerView::default()
        },
    ));
    planned
}

/// Every member kind on both networks: Vault accepts it, the producer's shape
/// check agrees, and the compact view bound holds its PCZT.
#[test]
fn every_member_kind_meets_its_producer_shape_and_view_bound() {
    check_members(NetworkId::Testnet);
}

#[test]
fn mainnet_member_kinds_meet_their_producer_shape_and_view_bound() {
    check_members(NetworkId::Mainnet);
}

fn check_members(network: NetworkId) {
    {
        let account = account_on(network);
        let members = ordinary_members(network, false)
            .into_iter()
            .chain(ordinary_members(network, true))
            .chain(quantum_safe_members(network));
        for planned in members {
            let Planned {
                name,
                network,
                branch,
                pczt,
                shape,
                view,
            } = planned;
            let policy = SpendPolicy::provisional_exact(network, branch);
            let request = request(&account, pczt.clone()).unwrap();
            let vault = account.validate_member(
                policy,
                request.children()[0].request(),
                SpendScope::Single,
            );
            assert!(vault.is_ok(), "{network:?} {name}: {:?}", vault.err());
            assert_eq!(policy.check_shape(&shape), Ok(()), "{network:?} {name}");
            // The planner counts a round's facts as these items, so they are
            // never fewer than the facts Vault keeps.
            let vault = vault.unwrap();
            let facts = vault.verified_facts();
            let kept = facts.shielded_inputs().len()
                + facts.shielded_outputs().len()
                + facts.transparent_inputs().len()
                + facts.transparent_outputs().len()
                + vault.review().quantum_safe_inputs.len();
            let planned_facts = SpendShape {
                review_items: ReviewItemRule::Ordinary,
                ..shape
            }
            .review_items()
            .unwrap();
            assert!(
                kept <= planned_facts,
                "{network:?} {name}: {kept} > {planned_facts}"
            );
            // The planner holds every member and refuses none of them.
            let (actual, bound) = (pczt.len(), view.upper_bound_bytes().unwrap());
            println!(
                "{network:?} {name}: PCZT {actual}, bound {bound}, slack {}",
                bound as i64 - actual as i64
            );
            assert!(actual <= bound, "{network:?} {name}: {actual} > {bound}");
            // What is left is fixed fields at their widest, and for many
            // Sapling notes or coins their witness positions and key indices.
            assert!(bound - actual <= 512, "{network:?} {name}");
            if shape.quantum_safe_inputs > 0 && view.amounts != VarintBytes::default() {
                assert!(bound - actual <= 48, "{network:?} {name}");
            }
            assert!(
                CompactSignerView::fit_one_request(&policy, &[(shape, view)]),
                "{network:?} {name}: bound {bound}, PCZT {actual}"
            );
        }
    }
    // Text and binary memos, and a change output without a user address.
    {
        let fixture = build_multiple_recipient_vault_fixture_for_seed_and_network(
            &SYNTHETIC_SENDER_SEED,
            4,
            network,
        )
        .unwrap();
        let view = CompactSignerView {
            actions: 5,
            recoverable_outputs: 5,
            signed_spends: 1,
            user_address_bytes: fixture.recipient_addresses.iter().map(String::len).sum(),
            memo_bytes: 3 * 512,
            ..CompactSignerView::default()
        };
        assert!(
            without_account_fvks(&fixture.signer_pczt).len() <= view.upper_bound_bytes().unwrap()
        );
    }
}

/// What a producer knows about a one-note payment before it builds it.
fn producer_view(built: &BuiltPayment, recipients: usize) -> CompactSignerView {
    CompactSignerView {
        actions: built.orchard_actions + built.ironwood_actions,
        recoverable_outputs: recipients + CHANGE,
        user_address_bytes: built.recipient_addresses.iter().map(String::len).sum(),
        ..CompactSignerView::default()
    }
}

fn producer_shape(built: &BuiltPayment, notes: usize) -> SpendShape {
    SpendShape {
        orchard_actions: built.orchard_actions,
        ironwood_actions: built.ironwood_actions,
        required_signatures: notes,
        ..SpendShape::default()
    }
}

#[test]
fn a_producer_sees_the_same_limits_vault_enforces() {
    let account = account();
    let policy = SpendPolicy::provisional_exact(NETWORK, SupportedConsensusBranch::Nu7);
    let largest = signing_limits::MAX_ACTIONS_PER_POOL - CHANGE;
    for orchard in [true, false] {
        for recipients in [25, 50] {
            let built = split_payment(orchard, 1, recipients);
            assert_eq!(policy.check_shape(&producer_shape(&built, 1)), Ok(()));
            let view = producer_view(&built, recipients);
            assert!(view.fits_signer_pczt(), "{orchard} {recipients}");
            // For a full transaction the bound stays within a tenth of the
            // measured view; its fixed part weighs more on a small one.
            let bound = view.upper_bound_bytes().unwrap();
            if recipients == 50 {
                assert!(bound * 10 <= built.signer_pczt.len() * 11, "{bound}");
            }
            assert!(request(&account, built.signer_pczt.clone()).is_ok());
        }
    }
    let refused = |pczt: Vec<u8>, shape: SpendShape, cause| {
        assert_eq!(policy.check_shape(&shape), Err(cause));
        let request = request(&account, pczt).unwrap();
        let core =
            account.validate_member(policy, request.children()[0].request(), SpendScope::Single);
        assert!(
            core.is_err(),
            "Vault refuses what the producer check refuses"
        );
    };
    // One Ironwood action over the per-pool limit.
    let over_pool = split_payment(false, 1, largest + 1);
    let shape = producer_shape(&over_pool, 1);
    refused(
        over_pool.signer_pczt.clone(),
        shape,
        SpendError::ResourceActions,
    );
    // Orchard funding: the largest Ironwood payment is two review items over.
    let over_items = split_payment(true, 1, largest);
    let shape = producer_shape(&over_items, 1);
    refused(
        over_items.signer_pczt.clone(),
        shape,
        SpendError::ResourceReviewItems,
    );
    // Shielding one coin more than Vault signs.
    let coins = vizor_vault_protocol::MAX_ACTION_SIGNATURES + 1;
    let (over_signatures, _) = planned_payment(
        NETWORK,
        "shield 65 coins".into(),
        Payment {
            coins,
            change: 1,
            ..Payment::default()
        }
        .funded(),
    );
    refused(
        over_signatures.pczt,
        over_signatures.shape,
        SpendError::ResourceSignatures,
    );
}

/// A send of this many Orchard notes to one Ironwood recipient with change.
fn orchard_send(notes: usize, key_paths: bool) -> Payment {
    Payment {
        orchard_notes: notes,
        recipients: 1,
        change: 1,
        spend_derivations: key_paths,
        ..Payment::default()
    }
    .funded()
}

/// Whether the planner and Vault each take this member as one request.
fn taken(account: &SigningAccountContext, planned: &Planned) -> (bool, bool) {
    let policy = SpendPolicy::provisional_exact(NETWORK, planned.branch);
    let bound = planned.view.upper_bound_bytes().unwrap();
    assert!(planned.pczt.len() <= bound, "{}", planned.name);
    println!(
        "{}: PCZT {}, bound {bound}",
        planned.name,
        planned.pczt.len()
    );
    let vault = request(account, planned.pczt.clone()).is_ok_and(|request| {
        account
            .validate_member(policy, request.children()[0].request(), SpendScope::Single)
            .is_ok()
    });
    let plans = CompactSignerView::fit_one_request(&policy, &[(planned.shape, planned.view)]);
    (plans, vault)
}

/// The notes one send can spend, as the planner and Vault both limit them.
const MOST_ORCHARD_NOTES: usize = 61;
const MOST_ORCHARD_NOTES_WITH_KEY_PATHS: usize = 59;

#[test]
fn the_planner_covers_the_widest_compact_requests() {
    let account = account();
    for (key_paths, most) in [
        (false, MOST_ORCHARD_NOTES),
        (true, MOST_ORCHARD_NOTES_WITH_KEY_PATHS),
    ] {
        for widest in [false, true] {
            for (notes, fits) in [(most, true), (most + 1, false)] {
                let shape = orchard_send(notes, key_paths);
                let shape = if widest {
                    Payment {
                        spend_derivations: key_paths,
                        ..shape.widest()
                    }
                } else {
                    shape
                };
                let name = format!("{notes} Orchard notes, {key_paths} paths, {widest} widest");
                let (planned, _) = planned_payment(NETWORK, name, shape);
                // A 62-note request with small amounts still fits on the wire,
                // but not at the conservative widths reserved by the planner.
                let actual = fits || (!widest && !key_paths && notes == 62);
                assert_eq!(
                    taken(&account, &planned),
                    (fits, actual),
                    "{}",
                    planned.name
                );
            }
        }
    }
    // Ironwood outputs keep no ciphertext, so the signature and action limits
    // stop a send of Ironwood notes, not its bytes.
    let most = signing_limits::MAX_ACTIONS_PER_POOL;
    for (notes, fits) in [(most, true), (most + 1, false)] {
        let shape = Payment {
            ironwood_notes: notes,
            recipients: 1,
            change: 1,
            ..Payment::default()
        };
        let name = format!("{notes} Ironwood notes");
        let (planned, _) = planned_payment(NETWORK, name, shape.widest());
        assert_eq!(taken(&account, &planned), (fits, fits), "{}", planned.name);
    }
}

/// The most Orchard notes that sends of one request spend within each Wallet
/// transport profile, with and without spend key paths.
#[test]
fn the_most_orchard_notes_of_one_request_per_transport_profile() {
    let account = account();
    let commitment = account.account_export().account_commitment;
    let policy = SpendPolicy::provisional_exact(NETWORK, SupportedConsensusBranch::Nu7);
    let send = |notes, key_paths, first_input| {
        let shape = Payment {
            first_input,
            ..orchard_send(notes, key_paths)
        };
        planned_payment(NETWORK, format!("{notes} notes"), shape).0
    };
    let encoded = |members: &[&Planned], piece: usize| {
        let children = members
            .iter()
            .enumerate()
            .map(|(index, member)| {
                let id = RequestId::new([0xb0 + index as u8; 32]);
                let pczt = member.pczt.clone();
                let child = SigningRequest::new(id, NETWORK, commitment, pczt)?;
                Ok(SigningRoundRequestChild::new(index as u32, child))
            })
            .collect::<Result<_, Error>>()
            .ok()?;
        let operation = LogicalOperationId::new([0xbf; 32]);
        let request = SigningRoundRequest::new(operation, NETWORK, commitment, children).ok()?;
        let bytes = request.encode_sensitive().ok()?.len();
        frames(&request, piece).map(|_| bytes)
    };
    for (key_paths, most, mobile) in [
        (false, MOST_ORCHARD_NOTES, 40),
        (true, MOST_ORCHARD_NOTES_WITH_KEY_PATHS, 37),
    ] {
        let first = send(most, key_paths, 0);
        for (profile, piece, second) in [
            ("Mobile", MOBILE_FRAGMENT_BYTES, mobile),
            ("Desktop", WIDE_FRAGMENT_BYTES, most),
        ] {
            let next = send(second, key_paths, most);
            let members = [&first, &next];
            let bytes = encoded(&members, piece).unwrap();
            let planned = members.map(|member| (member.shape, member.view));
            assert!(CompactSignerView::fit_one_request(&policy, &planned));
            println!(
                "{profile}, key paths {key_paths}: {most} + {second} notes, {bytes} canonical request bytes"
            );
            // One more note exceeds the mobile transport limit or the
            // planner's per-member bound, even when short amounts fit.
            let over = send(second + 1, key_paths, most);
            if piece == MOBILE_FRAGMENT_BYTES {
                assert_eq!(encoded(&[&first, &over], piece), None);
            } else {
                assert!(!CompactSignerView::fit_one_request(
                    &policy,
                    &[(first.shape, first.view), (over.shape, over.view)]
                ));
            }
        }
    }
}
