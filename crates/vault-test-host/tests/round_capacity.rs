//! Public synthetic round member measurements. Stop at validation and
//! projection: request, review and response geometry of ordinary payments,
//! and the producer's shape check and compact view bound on every kind of
//! member a round accepts. Signing and the packed-request budgets go through
//! the vault-mobile gate tests.
use vault_core::{
    SupportedConsensusBranch, round_validation,
    round_validation::recompute_candidate_review,
    signing_account::SigningAccountContext,
    signing_round_verification::{SigningRoundLimits, SigningRoundPrepareError},
    spend::{
        CompactSignerView, OutputRole, ReviewItemRule, SpendError, SpendPolicy, SpendScope,
        SpendShape,
    },
};
use vault_protocol::{
    Error, NetworkId, RequestId, SigningRequest, UrFragmentEncoder,
    logical_manifest::LogicalOperationId,
    signing_limits,
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};
use vault_store::native_vault::VaultDraft;
use vault_test_host::{
    fixture::{
        SYNTHETIC_SENDER_SEED, build_multiple_recipient_vault_fixture_for_seed_and_network,
        signer_view_bytes, synthetic_nu7_target_height,
    },
    payment_fixture::{BuiltPayment, Payment, build_payment, build_tex_payment},
    pq_wallet::{Output, PqWallet, Receiver},
    round_fixture,
    sapling_signing_measurement::{Destination, build_public_nu7_notes},
};

const NETWORK: NetworkId = NetworkId::Testnet;
const CHANGE: usize = 4;
/// The Wallet's Mobile request profile: at most 256 fragments of 300 bytes.
const MOBILE_FRAGMENT_BYTES: usize = 300;
const WIDE_FRAGMENT_BYTES: usize = 600;

fn account_on(network: NetworkId) -> SigningAccountContext {
    let mut words = [0; 24];
    words[23] = 102;
    let material = VaultDraft::restore_for_network(&words, network)
        .unwrap()
        .complete_restore()
        .unwrap();
    SigningAccountContext::from_account_export(&material.account_export().unwrap()).unwrap()
}

fn account() -> SigningAccountContext {
    account_on(NETWORK)
}

/// A payment of `recipients` recipients and four change outputs from
/// `notes` notes of one pool.
fn split_payment(orchard: bool, notes: usize, recipients: usize) -> BuiltPayment {
    let shape = Payment {
        orchard_notes: if orchard { notes } else { 0 },
        ironwood_notes: if orchard { 0 } else { notes },
        recipients,
        change: CHANGE,
        ..Payment::default()
    }
    .funded();
    build_payment(
        NETWORK,
        synthetic_nu7_target_height(NETWORK).unwrap(),
        shape,
    )
    .unwrap()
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
    UrFragmentEncoder::for_signing_round_request(request, piece)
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
) -> (BuiltPayment, SigningRoundRequest) {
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
         ironwood={} compact={} envelope={envelope} frames300={mobile:?} frames600={wide} \
         review_cbor={} member_json={} signatures={} response={} response_frames={} \
         core_budget={low}",
        built.orchard_actions,
        built.ironwood_actions,
        built.signer_pczt.len(),
        review.resource_usage.review_cbor_bytes,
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
        review.resource_usage.review_cbor_bytes as usize <= signing_limits::MAX_REVIEW_CBOR_BYTES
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
        assert!(built.signer_pczt.len() <= vault_protocol::MAX_PCZT_BYTES);
        assert!(frames(&request, MOBILE_FRAGMENT_BYTES).is_some());
    }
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

/// The shape and compact view a version 5 or 6 producer knows once it has
/// built `pczt`: its counts, padding included, and the user addresses it
/// attached. `signatures` and `memos` come from its plan.
fn planned_v6(
    name: String,
    network: NetworkId,
    pczt: Vec<u8>,
    signatures: usize,
    memos: usize,
) -> Planned {
    let parsed = pczt::Pczt::parse(&pczt).unwrap();
    let actions: Vec<_> = parsed
        .orchard()
        .actions()
        .iter()
        .chain(parsed.ironwood().actions())
        .collect();
    let addresses = |address: &Option<String>| address.as_ref().map_or(0, String::len);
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
        required_signatures: signatures,
        ..SpendShape::default()
    };
    let view = CompactSignerView {
        actions: actions.len(),
        paying_outputs: actions
            .iter()
            .filter(|action| action.output().value().is_some_and(|value| value > 0))
            .count(),
        user_address_bytes: actions
            .iter()
            .map(|action| addresses(action.output().user_address()))
            .chain(
                sapling
                    .outputs()
                    .iter()
                    .map(|o| addresses(o.user_address())),
            )
            .chain(
                transparent
                    .outputs()
                    .iter()
                    .map(|o| addresses(o.user_address())),
            )
            .sum(),
        memos,
        sapling_spends: sapling.spends().len(),
        sapling_outputs: sapling.outputs().len(),
        transparent_inputs: transparent.inputs().len(),
        transparent_outputs: transparent.outputs().len(),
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

/// Every kind of version 5 and 6 member: shielded sends from either pool or
/// both, many recipients and memos, P2PKH payments, shielding, migration,
/// both steps of a TEX payment and Sapling-funded sends with their padding.
fn ordinary_members(network: NetworkId) -> Vec<Planned> {
    let target = synthetic_nu7_target_height(network).unwrap();
    let mut planned = Vec::new();
    let mut add = |name: String, shape: Payment| {
        let built = build_payment(network, target, shape.funded()).unwrap();
        let memos = if shape.recipient_memo_bytes > 0 {
            shape.recipients
        } else {
            0
        };
        planned.push(planned_v6(
            name,
            network,
            built.signer_pczt.clone(),
            shape.orchard_notes + shape.ironwood_notes + shape.coins,
            memos,
        ));
        built
    };
    for notes in [1usize, 8, 32, 56] {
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
    for (recipients, change, memo) in [
        (1, 1, 0),
        (1, 4, 0),
        (50, 4, 0),
        (60, 4, 0),
        (1, 1, 512),
        (50, 1, 512),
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
    for notes in [1, 17, 56] {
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
        1,
        0,
    ));
    for destination in [
        Destination::ExternalIronwood,
        Destination::Ironwood,
        Destination::Transparent,
        Destination::OwnedTransparent,
        Destination::Sapling,
    ] {
        for spends in [1, 2, 16, 48] {
            let pczt = build_public_nu7_notes(network, 0..spends, destination)
                .unwrap()
                .serialize()
                .unwrap();
            planned.push(planned_v6(
                format!("Sapling {spends} notes to {destination:?}"),
                network,
                signer_view_bytes(&pczt).unwrap(),
                spends,
                0,
            ));
        }
    }
    planned
}

/// Version 7 members the Quantum-Safe wallet builds: payments of its coins,
/// move-in of ordinary coins and both steps of a Quantum-Safe TEX payment.
/// Their counts come from the plan.
fn quantum_safe_members(network: NetworkId) -> Vec<Planned> {
    let wallet = PqWallet::public_on(network, "").unwrap();
    let other = PqWallet::public_on(network, "other").unwrap();
    let mut planned = Vec::new();
    // P2PKH and Quantum-Safe address lengths, as Vault reviews them.
    const P2PKH_ADDRESS: usize = 35;
    const QUANTUM_SAFE_ADDRESS: usize = 128;
    let v7 = |name: String, pczt: Vec<u8>, shape: SpendShape, view: CompactSignerView| Planned {
        name,
        network,
        branch: SupportedConsensusBranch::Nu8,
        pczt,
        shape,
        view,
    };
    for coins in [1, 4, 16] {
        let mut payment = wallet.payment().unwrap();
        payment.inputs = vec![wallet.input(0).unwrap(); coins];
        // To a P2PKH address, change to the spent Quantum-Safe key.
        planned.push(v7(
            format!("Quantum-Safe payment of {coins} coins"),
            wallet.build(&payment).unwrap().pczt,
            SpendShape {
                quantum_safe_inputs: coins,
                transparent_outputs: 1,
                quantum_safe_outputs: 1,
                transparent_actions: coins.max(2),
                required_signatures: coins,
                review_items: ReviewItemRule::Version7 {
                    valued_ironwood_outputs: 0,
                },
                ..SpendShape::default()
            },
            CompactSignerView {
                quantum_safe_inputs: coins,
                transparent_outputs: 2,
                user_address_bytes: P2PKH_ADDRESS + QUANTUM_SAFE_ADDRESS,
                ..CompactSignerView::default()
            },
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
            planned.push(v7(
                format!("move-in of {coins} coins, external {external}"),
                wallet.build(&payment).unwrap().pczt,
                SpendShape {
                    transparent_inputs: coins,
                    quantum_safe_outputs: 1,
                    transparent_actions: coins.max(1),
                    required_signatures: coins,
                    review_items: ReviewItemRule::Version7 {
                        valued_ironwood_outputs: 0,
                    },
                    ..SpendShape::default()
                },
                CompactSignerView {
                    transparent_inputs: coins,
                    transparent_outputs: 1,
                    user_address_bytes: QUANTUM_SAFE_ADDRESS,
                    ..CompactSignerView::default()
                },
            ));
        }
    }
    // Coins shielded to the wallet, alone or beside one other output. The wide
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
    let wide: Vec<_> = (0..16u8)
        .map(|index| {
            let mut coin = coin.clone();
            coin.claimed_outpoint = Some(([index + 1; 32], (1 << 21) - 1));
            coin.claimed_value = Some(if index < 3 { 1 << 49 } else { 1 << 44 });
            coin
        })
        .collect();
    for (name, inputs, outputs) in [
        ("shield 1 coin", vec![coin.clone(); 1], vec![shielded()]),
        ("shield 16 coins", vec![coin.clone(); 16], vec![shielded()]),
        ("shield 16 wide coins", wide.clone(), vec![shielded()]),
        (
            "16 coins to Ironwood, Quantum-Safe change",
            vec![coin.clone(); 16],
            vec![own_quantum_safe.clone(), external.clone()],
        ),
        (
            "16 wide coins to Ironwood, Quantum-Safe change",
            wide,
            vec![own_quantum_safe, external],
        ),
        (
            "16 coins to P2PKH, Ironwood change",
            vec![coin; 16],
            vec![p2pkh, shielded()],
        ),
    ] {
        let coins = inputs.len();
        let of = |quantum_safe: bool| {
            outputs[..outputs.len() - 1]
                .iter()
                .filter(|output| matches!(output.to, Receiver::PqTransparent(_)) == quantum_safe)
                .count()
        };
        let (quantum_safe_outputs, transparent_outputs) = (of(true), of(false));
        let mut payment = wallet.shield().unwrap();
        payment.inputs = inputs;
        payment.outputs = outputs;
        planned.push(v7(
            name.into(),
            wallet.build(&payment).unwrap().pczt,
            SpendShape {
                ironwood_actions: 2,
                quantum_safe_inputs: coins,
                quantum_safe_outputs,
                transparent_outputs,
                transparent_actions: coins,
                required_signatures: coins,
                review_items: ReviewItemRule::Version7 {
                    valued_ironwood_outputs: 1,
                },
                ..SpendShape::default()
            },
            CompactSignerView {
                version_7_actions: 2,
                quantum_safe_inputs: coins,
                transparent_outputs: quantum_safe_outputs + transparent_outputs,
                ..CompactSignerView::default()
            },
        ));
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
    planned.push(v7(
        "Ironwood note to a Quantum-Safe address".into(),
        wallet.build_spending_own_note(&payment).unwrap().pczt,
        SpendShape {
            ironwood_actions: 2,
            quantum_safe_outputs: 1,
            transparent_actions: 1,
            required_signatures: 1,
            review_items: ReviewItemRule::Version7 {
                valued_ironwood_outputs: 1,
            },
            ..SpendShape::default()
        },
        CompactSignerView {
            version_7_actions: 2,
            transparent_outputs: 1,
            user_address_bytes: QUANTUM_SAFE_ADDRESS,
            ..CompactSignerView::default()
        },
    ));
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
            user_address_bytes: P2PKH_ADDRESS + 40,
            ..CompactSignerView::default()
        },
    ));
    planned
}

/// Every member kind on both networks: Vault accepts it, the producer's shape
/// check agrees, and the compact view bound holds its PCZT.
#[test]
fn every_member_kind_meets_its_producer_shape_and_view_bound() {
    for network in [NetworkId::Testnet, NetworkId::Mainnet] {
        let account = account_on(network);
        let members = ordinary_members(network)
            .into_iter()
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
            // The request planner refuses no kind Vault accepts, except where
            // the conservative view bound passes the PCZT limit. No
            // coin-funded kind has that exception.
            let bound = view.upper_bound_bytes().unwrap();
            let coin_funded = shape.review_items != ReviewItemRule::Ordinary
                && shape.transparent_inputs + shape.quantum_safe_inputs > 0;
            assert_eq!(
                CompactSignerView::fit_one_request(&policy, &[(shape, view)]),
                coin_funded || bound <= policy.max_signer_pczt_bytes,
                "{network:?} {name}: bound {bound}, PCZT {}",
                pczt.len()
            );
            let actual = pczt.len();
            println!(
                "{network:?} {name}: PCZT {actual}, bound {bound} ({:.2}x)",
                bound as f64 / actual as f64
            );
            assert!(actual <= bound, "{network:?} {name}: {actual} > {bound}");
        }
    }
    // Text and binary memos, and a change output without a user address.
    for network in [NetworkId::Testnet, NetworkId::Mainnet] {
        let fixture = build_multiple_recipient_vault_fixture_for_seed_and_network(
            &SYNTHETIC_SENDER_SEED,
            4,
            network,
        )
        .unwrap();
        let view = CompactSignerView {
            actions: 5,
            paying_outputs: 5,
            user_address_bytes: fixture.recipient_addresses.iter().map(String::len).sum(),
            memos: 3,
            ..CompactSignerView::default()
        };
        assert!(fixture.signer_pczt.len() <= view.upper_bound_bytes().unwrap());
    }
}

/// What a producer knows about a one-note payment before it builds it.
fn producer_view(built: &BuiltPayment, recipients: usize) -> CompactSignerView {
    CompactSignerView {
        actions: built.orchard_actions + built.ironwood_actions,
        paying_outputs: recipients + CHANGE,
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
            assert!(request(&account, built.signer_pczt).is_ok());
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
    refused(over_pool.signer_pczt, shape, SpendError::ResourceActions);
    // Orchard funding: the largest Ironwood payment is two review items over.
    let over_items = split_payment(true, 1, largest);
    let shape = producer_shape(&over_items, 1);
    refused(
        over_items.signer_pczt,
        shape,
        SpendError::ResourceReviewItems,
    );
    // Shielding one coin more than Vault signs.
    let coins = vault_protocol::MAX_ACTION_SIGNATURES + 1;
    let over_signatures = build_payment(
        NETWORK,
        synthetic_nu7_target_height(NETWORK).unwrap(),
        Payment {
            coins,
            change: 1,
            ..Payment::default()
        }
        .funded(),
    )
    .unwrap();
    let parsed = planned_v6(
        "shield 65 coins".into(),
        NETWORK,
        over_signatures.signer_pczt,
        coins,
        0,
    );
    refused(parsed.pczt, parsed.shape, SpendError::ResourceSignatures);
}
