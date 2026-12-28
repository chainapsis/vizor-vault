//! The reason a request is refused: another account's funds, or a request that is
//! itself incomplete or invalid.

use vizor_vault_core::{
    SupportedConsensusBranch,
    signing_account::SigningAccountContext,
    signing_round_verification::{
        PreparedCustodyFreeRound, SigningRoundLimits, SigningRoundPrepareError, prepare_request,
    },
    spend::{MissingData, SpendError, SpendPolicy},
};
use vizor_vault_protocol::{
    NetworkId, RequestId, SigningRequest,
    logical_manifest::LogicalOperationId,
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};
use vizor_vault_test_host::{
    fixture::{SYNTHETIC_SENDER_SEED, SYNTHETIC_VAULT_SEED, synthetic_nu6_3_target_height},
    payment_fixture::{BuiltPayment, PAID_ZAT, Payment, build_payment},
    pq_wallet::PqWallet,
    round_fixture::account_from_seed,
    sapling_tex_fixture,
};

const NETWORKS: [NetworkId; 2] = [NetworkId::Mainnet, NetworkId::Testnet];

/// Prepares `pczt` for the account of `seed`, which the request names as its account.
fn prepare(seed: &[u8], policy: SpendPolicy, pczt: &[u8]) -> Result<(), SigningRoundPrepareError> {
    prepare_members(seed, policy, &[pczt]).map(|_| ())
}

/// Prepares one round of `pczts`. The request id of each member is its position.
fn prepare_members(
    seed: &[u8],
    policy: SpendPolicy,
    pczts: &[&[u8]],
) -> Result<PreparedCustodyFreeRound, SigningRoundPrepareError> {
    let export = account_from_seed(policy.network, seed).unwrap();
    let context = SigningAccountContext::from_account_export(&export).unwrap();
    let members = (0u8..)
        .zip(pczts)
        .map(|(ordinal, pczt)| {
            let member = SigningRequest::new(
                RequestId::new([ordinal; 32]),
                policy.network,
                export.account_commitment,
                pczt.to_vec(),
            );
            SigningRoundRequestChild::new(ordinal.into(), member.unwrap())
        })
        .collect();
    let round = SigningRoundRequest::new(
        LogicalOperationId::new([0x32; 32]),
        policy.network,
        export.account_commitment,
        members,
    )
    .unwrap();
    let limits = SigningRoundLimits::for_signing_request().unwrap();
    prepare_request(&context, policy, round, limits)
}

fn build(network: NetworkId, payment: Payment) -> BuiltPayment {
    build_payment(
        network,
        synthetic_nu6_3_target_height(network).unwrap(),
        Payment {
            recipients: 1,
            change: 1,
            ..payment
        }
        .funded(),
    )
    .unwrap()
}

fn payment(network: NetworkId, payment: Payment) -> Vec<u8> {
    build(network, payment).signer_pczt
}

#[test]
fn funds_of_another_account_are_a_binding_error_for_every_fund_type() {
    for network in NETWORKS {
        let policy = SpendPolicy::provisional(network);
        let nu8 = SpendPolicy::provisional_exact(network, SupportedConsensusBranch::Nu8);
        let quantum_safe = PqWallet::public_on(network, "").unwrap();
        let (parent, child, _) = sapling_tex_fixture::pair_on(network);
        assert!(matches!(
            prepare(&SYNTHETIC_VAULT_SEED, policy, &parent),
            Err(SigningRoundPrepareError::Graph)
        ));
        let pair = [&parent[..], &child[..]];
        prepare_members(&SYNTHETIC_VAULT_SEED, policy, &pair).unwrap();
        assert!(matches!(
            prepare_members(&SYNTHETIC_SENDER_SEED, policy, &pair),
            Err(SigningRoundPrepareError::Binding)
        ));
        for (funds, policy, pczt) in [
            (
                "Orchard",
                policy,
                payment(
                    network,
                    Payment {
                        orchard_notes: 1,
                        ..Payment::default()
                    },
                ),
            ),
            (
                "Ironwood",
                policy,
                payment(
                    network,
                    Payment {
                        ironwood_notes: 1,
                        ..Payment::default()
                    },
                ),
            ),
            (
                "transparent",
                policy,
                payment(
                    network,
                    Payment {
                        coins: 1,
                        ..Payment::default()
                    },
                ),
            ),
            (
                "Quantum-Safe",
                nu8,
                quantum_safe
                    .build(&quantum_safe.payment().unwrap())
                    .unwrap()
                    .pczt,
            ),
        ] {
            assert_eq!(
                prepare(&SYNTHETIC_VAULT_SEED, policy, &pczt),
                Ok(()),
                "{network:?} {funds}: the owner"
            );
            assert_eq!(
                prepare(&SYNTHETIC_SENDER_SEED, policy, &pczt),
                Err(SigningRoundPrepareError::Binding),
                "{network:?} {funds}: another account"
            );
        }
    }
}

/// To another account, the owner's change looks like a payment without its recipient
/// address. That must not hide whose funds they are, wherever the change sits.
#[test]
fn another_accounts_change_does_not_hide_whose_funds_they_are() {
    let network = NetworkId::Testnet;
    let mut wrong = Vec::new();

    let mut change_first = 0;
    for pool in ["orchard", "ironwood"] {
        for notes in 1..=3 {
            for change in 1..=3 {
                for recipients in 0..=2 {
                    let pczt = build_payment(
                        network,
                        synthetic_nu6_3_target_height(network).unwrap(),
                        Payment {
                            orchard_notes: if pool == "orchard" { notes } else { 0 },
                            ironwood_notes: if pool == "ironwood" { notes } else { 0 },
                            change,
                            recipients,
                            ..Payment::default()
                        }
                        .funded(),
                    )
                    .unwrap()
                    .signer_pczt;
                    let wire = sapling_tex_fixture::wire(pczt::Pczt::parse(&pczt).unwrap());
                    let mut before_spends = wire["ironwood"]["actions"]
                        .as_array()
                        .unwrap()
                        .iter()
                        .take_while(|action| action["spend"]["value"] == 0);
                    change_first += usize::from(before_spends.any(|action| {
                        action["output"]["value"] != 0 && action["output"]["user_address"].is_null()
                    }));
                    let refused = prepare(
                        &SYNTHETIC_SENDER_SEED,
                        SpendPolicy::provisional(network),
                        &pczt,
                    );
                    if refused != Err(SigningRoundPrepareError::Binding) {
                        wrong.push(format!(
                            "{pool} notes {notes} change {change} recipients {recipients}: {refused:?}"
                        ));
                    }
                }
            }
        }
    }
    assert!(change_first > 0, "no request has change before its spends");

    // The version 7 builder shuffles its actions differently every time.
    let owner = PqWallet::public_on(network, "").unwrap();
    let nu8 = SpendPolicy::provisional_exact(network, SupportedConsensusBranch::Nu8);
    let mut note_payment = owner.move_in(0).unwrap();
    note_payment.note = Some(2_000_000);
    note_payment.outputs[0].value = Some(300_000);
    note_payment.outputs.extend(owner.shield().unwrap().outputs);
    for round in 0..12 {
        for (case, unsigned) in [
            ("note", owner.build_spending_own_note(&note_payment)),
            ("shielding", owner.build(&owner.shield().unwrap())),
            ("coins", owner.build(&owner.move_in(2).unwrap())),
        ] {
            let pczt = unsigned.unwrap().pczt;
            assert_eq!(
                prepare(owner.seed(), nu8, &pczt),
                Ok(()),
                "{case}: the owner"
            );
            let refused = prepare(&SYNTHETIC_SENDER_SEED, nu8, &pczt);
            if refused != Err(SigningRoundPrepareError::Binding) {
                wrong.push(format!("version 7 {case} {round}: {refused:?}"));
            }
        }
    }
    assert!(wrong.is_empty(), "{} wrong: {wrong:#?}", wrong.len());
}

#[test]
fn a_request_that_leaves_out_needed_data_says_what_is_missing() {
    use sapling_tex_fixture::restore_derivations;
    use serde_json::Value;

    // The JSON form drops transparent key paths.
    fn edited(pczt: &[u8], edit: impl FnOnce(&mut Value)) -> Vec<u8> {
        let mut wire = sapling_tex_fixture::wire(pczt::Pczt::parse(pczt).unwrap());
        edit(&mut wire);
        sapling_tex_fixture::bytes(wire)
    }
    fn action(wire: &mut Value, side: &str, wanted: impl Fn(u64) -> bool) -> usize {
        wire["ironwood"]["actions"]
            .as_array()
            .unwrap()
            .iter()
            .position(|action| wanted(action[side]["value"].as_u64().unwrap()))
            .unwrap()
    }

    for network in NETWORKS {
        let policy = SpendPolicy::provisional(network);
        let ironwood = build(
            network,
            Payment {
                ironwood_notes: 1,
                ..Payment::default()
            },
        );
        let coins = payment(
            network,
            Payment {
                coins: 1,
                transparent_recipients: 1,
                ..Payment::default()
            },
        );
        let refused = |pczt: &[u8], missing, case: &str| {
            assert_eq!(
                prepare(&SYNTHETIC_VAULT_SEED, policy, pczt),
                Err(SigningRoundPrepareError::InvalidTransaction(
                    SpendError::MissingData(missing)
                )),
                "{network:?} {case}"
            );
        };
        for complete in [
            edited(&ironwood.signer_pczt, |_| ()),
            restore_derivations(edited(&coins, |_| ()), &coins),
        ] {
            assert_eq!(prepare(&SYNTHETIC_VAULT_SEED, policy, &complete), Ok(()));
        }

        refused(
            &ironwood.original_pczt,
            MissingData::Memo,
            "PCZT not reduced to its signer view",
        );
        refused(
            &edited(&ironwood.signer_pczt, |wire| {
                let index = action(wire, "output", |value| value == PAID_ZAT);
                wire["ironwood"]["actions"][index]["output"]["user_address"] = Value::Null;
            }),
            MissingData::RecipientAddress,
            "Ironwood recipient",
        );
        // A missing `rho` does not get this far: `rseed` cannot be parsed without it.
        for field in ["recipient", "rseed", "alpha"] {
            refused(
                &edited(&ironwood.signer_pczt, |wire| {
                    let index = action(wire, "spend", |value| value != 0);
                    wire["ironwood"]["actions"][index]["spend"][field] = Value::Null;
                }),
                MissingData::NoteData,
                field,
            );
        }
        refused(
            &restore_derivations(
                edited(&coins, |wire| {
                    wire["transparent"]["outputs"][0]["user_address"] = Value::Null;
                }),
                &coins,
            ),
            MissingData::RecipientAddress,
            "transparent recipient",
        );
        refused(
            &edited(&coins, |_| ()),
            MissingData::KeyPath,
            "transparent input",
        );
    }
}

/// Members are checked side by side, which must not change what a round reports.
#[test]
fn a_round_keeps_member_order_and_reports_its_first_refused_member() {
    let network = NetworkId::Testnet;
    let policy = SpendPolicy::provisional(network);
    let built: Vec<_> = (0..9)
        .map(|first_input| {
            build(
                network,
                Payment {
                    ironwood_notes: 1,
                    first_input,
                    first_recipient: first_input,
                    ..Payment::default()
                },
            )
        })
        .collect();
    let foreign = payment(
        network,
        Payment {
            coins: 1,
            ..Payment::default()
        },
    );
    let valid: Vec<&[u8]> = built.iter().map(|b| b.signer_pczt.as_slice()).collect();
    // Not reduced to its signer view, and without its key path.
    let no_memo = built[0].original_pczt.as_slice();
    let no_path = sapling_tex_fixture::bytes(sapling_tex_fixture::wire(
        pczt::Pczt::parse(&foreign).unwrap(),
    ));
    let missing =
        |data| SigningRoundPrepareError::InvalidTransaction(SpendError::MissingData(data));
    let faults = [
        (no_memo, missing(MissingData::Memo)),
        (no_path.as_slice(), missing(MissingData::KeyPath)),
    ];

    for count in 1..=valid.len() {
        let round = prepare_members(&SYNTHETIC_VAULT_SEED, policy, &valid[..count]).unwrap();
        let order: Vec<_> = round
            .member_reviews()
            .map(|(ordinal, review)| (ordinal, review.payment().unwrap().request_id))
            .collect();
        let requested: Vec<_> = (0..count as u32).map(|n| (n, [n as u8; 32])).collect();
        assert_eq!(order, requested);
    }

    // One, two and three members to a worker, with each fault before the other.
    for count in [2, 5, 9] {
        for (first, later) in (0..count).flat_map(|a| (a + 1..count).map(move |b| (a, b))) {
            for (early, late) in [(&faults[0], &faults[1]), (&faults[1], &faults[0])] {
                let mut members = valid[..count].to_vec();
                members[first] = early.0;
                members[later] = late.0;
                let refused = prepare_members(&SYNTHETIC_VAULT_SEED, policy, &members);
                assert_eq!(
                    refused.err().as_ref(),
                    Some(&early.1),
                    "{first} and {later} of {count}"
                );
            }
        }
    }
}

/// The owner's change needs no address text. Text that Vault could not show only
/// matters on a payment to somebody else.
#[test]
fn unreadable_address_text_is_refused_on_payments_and_change() {
    let network = NetworkId::Testnet;
    let policy = SpendPolicy::provisional(network);
    let request = build(
        network,
        Payment {
            ironwood_notes: 1,
            ..Payment::default()
        },
    )
    .signer_pczt;
    let too_long = "u".repeat(vizor_vault_core::MAX_REVIEW_ADDRESS_BYTES + 1);
    for (text, expected) in [
        (too_long.as_str(), SigningRoundPrepareError::ResourceLimit),
        (
            "u1 not one word",
            SigningRoundPrepareError::InvalidTransaction(SpendError::InvalidAddress(
                "invalid user address".to_owned(),
            )),
        ),
    ] {
        let labelled = |paid_out: bool| {
            let mut wire = sapling_tex_fixture::wire(pczt::Pczt::parse(&request).unwrap());
            let output = wire["ironwood"]["actions"]
                .as_array_mut()
                .unwrap()
                .iter_mut()
                .map(|action| &mut action["output"])
                .find(|output| output["value"] != 0 && (output["value"] == PAID_ZAT) == paid_out)
                .unwrap();
            output["user_address"] = text.into();
            prepare(
                &SYNTHETIC_VAULT_SEED,
                policy,
                &sapling_tex_fixture::bytes(wire),
            )
        };
        assert_eq!(labelled(false).unwrap_err(), expected, "{text}: change");
        assert_eq!(labelled(true), Err(expected), "{text}: payment");
    }
}
