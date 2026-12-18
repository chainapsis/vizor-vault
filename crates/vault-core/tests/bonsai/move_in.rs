//! Ordinary coins to the account's own post-quantum key: request to signatures to
//! completed transaction, and every refusal. Each refusal is asserted for review and,
//! separately, for signing. Only a false claim to a post-quantum key passes review,
//! which has no seed, and is refused at signing.

use vault_core::bonsai::{
    PqAccount, PqAction, PqError, PqOutputKind, PqOutputRole, PqSpend, review, sign,
};
use vault_protocol::{
    AccountCommitment, NetworkId, PoolId, RequestId, ReviewHash,
    pq_transparent::{PqTransparentRequest, PqTransparentResponse},
};
use vault_test_host::pq_wallet::{
    COIN_VALUE, Coin, EXPIRY_HEIGHT, Origin, Output, Payment, Receiver, SEND_VALUE,
};

use super::common::*;

/// How every P2PKH script begins, after its length.
const P2PKH: [u8; 4] = [25, 0x76, 0xa9, 20];

fn request_with(network: NetworkId, pczt: &[u8], funding: &[&[u8]]) -> PqTransparentRequest {
    PqTransparentRequest::new(RequestId::new([9; 32]), network, COMMITMENT, pczt, funding).unwrap()
}

fn request(pczt: &[u8]) -> PqTransparentRequest {
    request_with(NetworkId::Testnet, pczt, &[])
}

fn export(payment: &Payment) -> PqTransparentRequest {
    request(&wallet().build(payment).unwrap().pczt)
}

/// The refusal, which review and signing must agree on.
fn refusal_for(account: PqAccount, request: &PqTransparentRequest) -> PqError {
    let reviewed = review(account, request).unwrap_err();
    let signed = sign(wallet().seed(), account, request, ReviewHash::new([0; 32])).unwrap_err();
    assert_eq!(reviewed, signed);
    reviewed
}

fn refusal(payment: &Payment) -> PqError {
    refusal_for(account(), &export(payment))
}

/// Approves what review shows, and signs it.
fn signed(request: &PqTransparentRequest) -> Result<Vec<[u8; 64]>, PqError> {
    signed_for(wallet().seed(), account(), request)
}

fn signed_for(
    seed: &[u8],
    account: PqAccount,
    request: &PqTransparentRequest,
) -> Result<Vec<[u8; 64]>, PqError> {
    let response = sign(seed, account, request, review(account, request)?.hash())?;
    // Everything crosses as encoded bytes.
    let response = PqTransparentResponse::decode(&response.encode().unwrap()).unwrap();
    response.verify_binding(request).unwrap();
    assert!(response.signatures().is_empty());
    Ok((0..)
        .zip(response.transparent_signatures())
        .map(|(index, signature)| {
            assert_eq!(
                (signature.pool, signature.action_index),
                (PoolId::Transparent, index)
            );
            signature.compact().unwrap()
        })
        .collect())
}

/// Returns part of the value to an address of the wallet's own.
fn returning(scope: u32, child: u32) -> Output {
    Output {
        to: wallet().own_address(scope, child).unwrap(),
        value: Some(SEND_VALUE),
        origin: None,
    }
}

#[test]
fn mainnet_move_in_signatures_apply_only_with_mainnet_paths() {
    let (wallet, account) = selected(NetworkId::Mainnet);
    for count in [1, 2, 20] {
        let mut payment = wallet.move_in(count).unwrap();
        payment.outputs.push(Output {
            to: wallet.own_address(0, 0).unwrap(),
            value: Some(SEND_VALUE),
            origin: None,
        });
        let unsigned = wallet.build(&payment).unwrap();
        let request = envelope(&account, &unsigned);
        let shown = review(account, &request).unwrap();
        assert!(shown.outputs()[0].address().starts_with("t1"));
        assert!(shown.outputs()[1].address().starts_with("tu1"));
        let signatures = signed_for(wallet.seed(), account, &request).unwrap();
        let (expected, transaction) = wallet.sign_coins_itself(&unsigned).unwrap();
        assert!(signatures == expected);
        assert!(unsigned.complete_coins(&signatures).unwrap() == transaction);
        payment.coins.last_mut().unwrap().derivations[0].path[1] = HARDENED | 1;
        let changed = wallet.build(&payment).unwrap();
        assert_eq!(
            refusal_for(account, &envelope(&account, &changed)),
            PqError::KeyOrigin
        );
    }
}

#[test]
fn every_signature_is_the_one_upstream_makes() {
    let wallet = wallet();
    // The widest request body for each number of inputs.
    for (count, widest) in [(1u32, 431), (5, 1_065), (20, 3_436)] {
        for change in [false, true] {
            let mut payment = wallet.move_in(0).unwrap();
            payment.coins = (0..count)
                .map(|position| wallet.coin(position % 3, position * 7).unwrap())
                .collect();
            if change {
                // A coin that is not the first, where there is one.
                let last = payment.coins[payment.coins.len() - 1].key;
                payment.outputs.push(returning(last.0, last.1));
            }
            let unsigned = wallet.build(&payment).unwrap();
            assert!(unsigned.funding.is_empty());
            let body = request(&unsigned.pczt).encode().unwrap();
            assert!(body.len() <= widest, "{count}: {}", body.len());
            let request = PqTransparentRequest::decode(&body).unwrap();

            let review = accept(&request);
            let inputs = count as usize;
            assert_eq!(review.spend(), PqSpend::MoveIn { inputs });
            assert_eq!(review.input_value(), u64::from(count) * COIN_VALUE);
            assert_eq!(review.fee(), unsigned.fee);
            // The producer and review apply the same NU8 rule to the P2PKH
            // estimate including its v7 sighash record and the actual outputs.
            assert!(!review.fee_above_standard());

            let signatures = signed(&request).unwrap();
            let (upstream, transaction) = wallet.sign_coins_itself(&unsigned).unwrap();
            assert_eq!(signatures, upstream);
            assert_eq!(unsigned.complete_coins(&signatures).unwrap(), transaction);
        }
    }
}

#[test]
fn a_move_in_reviews_its_external_pq_output_as_an_own_address_payment() {
    let wallet = wallet();
    let mut payment = wallet.move_in(2).unwrap();
    payment.outputs.push(returning(0, 1));
    let unsigned = wallet.build(&payment).unwrap();
    let review = accept(&request(&unsigned.pczt));
    assert_eq!(unsigned.fee, 15_000);
    assert_eq!(review.expiry_height(), EXPIRY_HEIGHT);
    let [change, moved] = review.outputs() else {
        panic!("change and a post-quantum output");
    };
    // Proven, so it needs no claim.
    assert_eq!(change.kind(), PqOutputKind::TransparentChange);
    assert!(change.address().starts_with("tm"));
    assert_eq!(change.value(), SEND_VALUE);
    assert!(!change.is_claimed_own_key() && change.stays_in_account());
    assert_eq!(moved.kind(), PqOutputKind::PqTransparent);
    assert!(moved.address().starts_with("tutest1"));
    assert_eq!(moved.value(), 2 * COIN_VALUE - SEND_VALUE - unsigned.fee);
    assert!(moved.is_claimed_own_key() && !moved.stays_in_account());

    // One more zatoshi of fee, out of the change.
    let of = |value| [varint(value), P2PKH.to_vec()].concat();
    let pczt = replace_once(&unsigned.pczt, &of(SEND_VALUE), &of(SEND_VALUE - 1));
    let pczt = with_fee_plus_one(&pczt, unsigned.fee);
    let review = accept(&request(&pczt));
    assert_eq!(review.fee(), unsigned.fee + 1);
    assert!(review.fee_above_standard());
}

#[test]
fn a_pathless_return_uses_only_the_matching_proven_input_index() {
    let limit = vault_protocol::TRANSPARENT_INDEX_WARNING_THRESHOLD;
    let mut payment = wallet().move_in(0).unwrap();
    payment.coins = vec![
        wallet().coin(0, limit).unwrap(),
        wallet().coin(1, limit + 1).unwrap(),
    ];
    for (scope, child, expected) in [(0, limit, false), (1, limit + 1, true)] {
        payment.outputs.truncate(1);
        payment.outputs.push(returning(scope, child));
        let reviewed = accept(&export(&payment));
        assert_eq!(reviewed.change_index_unusual(), expected);
        assert_eq!(reviewed.kept_value(), SEND_VALUE);
        assert_eq!(
            reviewed.outputs()[0].kind(),
            PqOutputKind::TransparentChange
        );
    }
}

#[test]
fn every_input_must_be_proven_ours() {
    type Edit = fn(&mut Coin);
    let origin = PqError::KeyOrigin;
    let cases: [(&str, Edit, PqError); 14] = [
        ("no path", |c| c.derivations.clear(), origin),
        (
            "two paths",
            |c| {
                c.derivations
                    .push(wallet().coin(0, 5).unwrap().derivations[0].clone())
            },
            origin,
        ),
        (
            "another seed",
            |c| c.derivations[0].seed_fingerprint[0] ^= 1,
            origin,
        ),
        ("purpose", |c| c.derivations[0].path[0] += 1, origin),
        (
            "plain purpose",
            |c| c.derivations[0].path[0] -= HARDENED,
            origin,
        ),
        (
            "Mainnet",
            |c| c.derivations[0].path[1] = 133 | HARDENED,
            origin,
        ),
        ("account", |c| c.derivations[0].path[2] += 1, origin),
        ("scope", |c| c.derivations[0].path[3] = 3, origin),
        (
            "hardened scope",
            |c| c.derivations[0].path[3] = HARDENED,
            origin,
        ),
        (
            "hardened child",
            |c| c.derivations[0].path[4] |= HARDENED,
            origin,
        ),
        ("long path", |c| c.derivations[0].path.push(0), origin),
        // The key at the path is not the listed one.
        (
            "child",
            |c| c.derivations[0].path[4] += 1,
            PqError::NotOwned,
        ),
        (
            "key",
            |c| {
                c.derivations[0].public_key = wallet().coin(0, 5).unwrap().derivations[0].public_key
            },
            PqError::NotOwned,
        ),
        // Both agree, but the coin is paid to another of our keys.
        (
            "coin",
            |c| c.derivations = wallet().coin(0, 5).unwrap().derivations,
            PqError::NotOwned,
        ),
    ];
    for (name, change, expected) in cases {
        // Not only the first input is checked.
        for position in 0..2 {
            let mut payment = wallet().move_in(2).unwrap();
            change(&mut payment.coins[position]);
            assert_eq!(refusal(&payment), expected, "{name} {position}");
        }
    }
    // Another seed's coin under our path and fingerprint.
    let mut payment = wallet().move_in(1).unwrap();
    let pczt = other_wallet().build(&payment).unwrap().pczt;
    assert_eq!(refusal_for(account(), &request(&pczt)), PqError::NotOwned);
    payment.coins = vec![other_wallet().coin(0, 0).unwrap()];
    payment.coins[0].derivations[0].seed_fingerprint = account().seed_fingerprint;
    let foreign = request(&other_wallet().build(&payment).unwrap().pczt);
    assert_eq!(refusal_for(account(), &foreign), PqError::NotOwned);

    // Even viewing data that calls it ours does not make the seed sign it.
    let misled = PqAccount {
        transparent_account: other_wallet().account_public_key().unwrap(),
        ..account()
    };
    let approved = review(misled, &foreign).unwrap().hash();
    assert_eq!(
        sign(wallet().seed(), misled, &foreign, approved).unwrap_err(),
        PqError::NotOwned
    );
}

#[test]
fn transparent_outputs_only_return_to_a_proven_input() {
    let wallet = wallet();
    // Other people's addresses, and our own that no input is proven to hold.
    let mut addresses = vec![Receiver::P2pkh, Receiver::P2sh];
    for (scope, child) in [(0, 2), (1, 0), (2, 1)] {
        addresses.push(wallet.own_address(scope, child).unwrap());
    }
    for to in addresses {
        let mut payment = wallet.move_in(2).unwrap();
        payment.outputs.push(returning(0, 0));
        payment.outputs.push(Output {
            to,
            value: Some(SEND_VALUE),
            origin: None,
        });
        assert_eq!(refusal(&payment), PqError::Unsupported, "{to:?}");
    }
}

#[test]
fn a_claim_to_our_seed_must_name_our_first_key() {
    let wallet = wallet();
    // A post-quantum output is ours only under our first key. A restored wallet might
    // not look as far as any other.
    let mut foreign_account = wallet.origin(0).unwrap();
    foreign_account.account = 1;
    for (key, origin) in [
        (wallet.commitment(0), Some(foreign_account)),
        (wallet.commitment(1), wallet.origin(1).ok()),
        (wallet.commitment(10), wallet.origin(10).ok()),
        (wallet.commitment(11), wallet.origin(11).ok()),
    ] {
        for value in [Some(SEND_VALUE), None] {
            let mut payment = wallet.move_in(1).unwrap();
            // Beside an output that is ours, or alone.
            payment.outputs.truncate(usize::from(value.is_some()));
            payment.outputs.push(Output {
                to: Receiver::PqTransparent(*key.as_ref().unwrap()),
                value,
                origin,
            });
            assert_eq!(refusal(&payment), PqError::KeyOrigin, "{origin:?}");
        }
    }
}

/// Signs the request as review showed it and checks the signatures against upstream.
fn signs_as_upstream(unsigned: &vault_test_host::pq_wallet::Unsigned) {
    let signatures = signed(&request(&unsigned.pczt)).unwrap();
    let (expected, transaction) = wallet().sign_coins_itself(unsigned).unwrap();
    assert!(signatures == expected);
    assert!(unsigned.complete_coins(&signatures).unwrap() == transaction);
}

#[test]
fn another_wallets_quantum_safe_address_is_a_payment_shown_and_signed() {
    let wallet = wallet();
    let stranger = other_wallet();
    // No origin of this seed: whoever holds the key, the output is a recipient.
    for (key, origin) in [
        (stranger.commitment(0), None),
        (stranger.commitment(0), stranger.origin(0).ok()),
        (wallet.commitment(0), None),
    ] {
        let paid = Receiver::PqTransparent(*key.as_ref().unwrap());
        let mut payment = wallet.move_in(2).unwrap();
        payment.outputs = vec![Output {
            to: paid,
            value: None,
            origin,
        }];
        let unsigned = wallet.build(&payment).unwrap();
        let shown = accept(&request(&unsigned.pczt));
        assert_eq!(shown.spend(), PqSpend::MoveIn { inputs: 2 });
        assert_eq!(shown.action(), PqAction::Send);
        let [recipient] = shown.outputs() else {
            panic!("one recipient");
        };
        assert_eq!(recipient.kind(), PqOutputKind::PqTransparent);
        assert_eq!(recipient.role(), PqOutputRole::Recipient);
        assert!(!recipient.is_claimed_own_key() && !recipient.stays_in_account());
        assert!(recipient.address().starts_with("tutest1"));
        let Receiver::PqTransparent(commitment) = paid else {
            unreachable!()
        };
        assert_eq!(recipient.address(), pq_address(commitment));
        assert_eq!(recipient.value(), 2 * COIN_VALUE - unsigned.fee);
        assert!(recipient.in_headline(shown.action()));
        assert_eq!(shown.headline_value(), recipient.value());
        assert_eq!(shown.recipient_count(), 1);
        assert_eq!(shown.kept_value(), 0);
        assert_eq!(shown.total_leaving(), 2 * COIN_VALUE);
        signs_as_upstream(&unsigned);

        // With change to a proven input.
        payment.outputs[0].value = Some(SEND_VALUE);
        payment.outputs.push(Output {
            value: None,
            ..returning(0, 1)
        });
        let unsigned = wallet.build(&payment).unwrap();
        let shown = accept(&request(&unsigned.pczt));
        assert_eq!(shown.action(), PqAction::Send);
        assert_eq!(shown.headline_value(), SEND_VALUE);
        assert_eq!(
            shown.kept_value(),
            2 * COIN_VALUE - SEND_VALUE - unsigned.fee
        );
        assert_eq!(shown.total_leaving(), SEND_VALUE + unsigned.fee);
        signs_as_upstream(&unsigned);
    }
}

#[test]
fn two_external_recipients_on_move_in_are_refused() {
    let other = other_wallet();
    let mut payment = wallet().move_in(2).unwrap();
    payment.outputs[0].origin = None;
    payment.outputs[0].to = Receiver::PqTransparent(other.commitment(0).unwrap());
    payment.outputs.push(Output {
        to: Receiver::PqTransparent(other.commitment(1).unwrap()),
        value: Some(SEND_VALUE),
        origin: Some(other.origin(1).unwrap()),
    });
    assert_eq!(refusal(&payment), PqError::MultipleExternalRecipients);
}

#[test]
fn a_move_in_can_also_pay_another_wallet() {
    let wallet = wallet();
    let external = other_wallet().commitment(0).unwrap();
    let mut payment = wallet.move_in(2).unwrap();
    // Our first key, claimed, takes what is left.
    payment.outputs.push(Output {
        to: Receiver::PqTransparent(external),
        value: Some(SEND_VALUE),
        origin: None,
    });
    let unsigned = wallet.build(&payment).unwrap();
    let shown = accept(&request(&unsigned.pczt));
    assert_eq!(shown.action(), PqAction::Send);
    let [own, paid] = shown.outputs() else {
        panic!("an own and an external output");
    };
    assert_eq!(own.role(), PqOutputRole::OwnAddressPayment);
    assert!(own.is_claimed_own_key());
    assert_eq!(paid.role(), PqOutputRole::Recipient);
    assert!(!paid.is_claimed_own_key());
    assert_eq!(paid.address(), pq_address(external));
    assert_eq!(paid.value(), SEND_VALUE);
    // Both count as sent and as leaving.
    assert_eq!(shown.recipient_count(), 2);
    assert_eq!(shown.headline_value(), 2 * COIN_VALUE - unsigned.fee);
    assert_eq!(shown.total_leaving(), 2 * COIN_VALUE);
    signs_as_upstream(&unsigned);

    // Our claim is still proven when another wallet is paid beside it: a false one
    // passes review and is never signed.
    payment.outputs[0].to = Receiver::PqTransparent(wallet.commitment(1).unwrap());
    payment.outputs[0].origin = Some(Origin {
        public_key: wallet.origin(1).unwrap().public_key,
        ..wallet.origin(0).unwrap()
    });
    let request = export(&payment);
    let shown = accept(&request);
    assert!(shown.outputs()[0].is_claimed_own_key());
    assert_eq!(shown.outputs()[1].role(), PqOutputRole::Recipient);
    assert_eq!(signed(&request).unwrap_err(), PqError::NotOwned);
}

/// The Quantum-Safe address review shows for a commitment.
fn pq_address(commitment: [u8; 32]) -> String {
    use zcash_address::unified::{PqReceiver, PqScheme, pq_lookup};
    pq_lookup::encode(
        zcash_protocol::consensus::NetworkType::Test,
        PqReceiver::new(PqScheme::Bonsai, commitment),
    )
}

#[test]
fn a_false_claim_is_shown_and_never_signed() {
    let wallet = wallet();
    // Our origin, for a key that is not the one it derives.
    let other = other_wallet();
    for (paid, key) in [(&other, 0), (&wallet, 1)] {
        let mut payment = wallet.move_in(1).unwrap();
        payment.outputs[0].to = Receiver::PqTransparent(paid.commitment(key).unwrap());
        payment.outputs[0].origin = Some(Origin {
            public_key: paid.origin(key).unwrap().public_key,
            ..wallet.origin(0).unwrap()
        });
        let request = export(&payment);
        assert!(accept(&request).outputs()[0].is_claimed_own_key());
        assert_eq!(signed(&request).unwrap_err(), PqError::NotOwned);
    }
    // Our origin for a key the output does not pay is refused at review.
    let mut payment = wallet.move_in(1).unwrap();
    payment.outputs[0].to = Receiver::PqTransparent(wallet.commitment(1).unwrap());
    assert_eq!(refusal(&payment), PqError::KeyOrigin);
}

#[test]
fn a_misstated_coin_gets_signatures_for_no_coin() {
    let wallet = wallet();
    // Two values exchanged: the same transaction and the same fee, so only the
    // commitment to each coin differs.
    let mut truth = wallet.move_in(2).unwrap();
    truth.coins[0].value = 1_000_000;
    truth.coins[1].value = 2_000_000;
    let mut lie = truth.clone();
    lie.coins[0].claimed_value = Some(2_000_000);
    lie.coins[1].claimed_value = Some(1_000_000);
    let (truth, lie) = (wallet.build(&truth).unwrap(), wallet.build(&lie).unwrap());
    assert_eq!(truth.fee, lie.fee);

    let honest = signed(&request(&truth.pczt)).unwrap();
    // Review cannot know, so it accepts the lie.
    let misled = signed(&request(&lie.pczt)).unwrap();
    truth.complete_coins(&honest).unwrap();
    assert!(truth.complete_coins(&misled).is_err());
    // Nor can one request's signatures complete another's.
    assert!(truth.complete_coins(&[honest[0], misled[1]]).is_err());
    assert!(truth.complete_coins(&[misled[0], honest[1]]).is_err());
}

#[test]
fn only_plain_unsigned_coins_are_signed() {
    let wallet = wallet();
    let mut payment = wallet.move_in(1).unwrap();
    payment.coins[0].claimed_outpoint = Some(([0xa0; 32], 1));
    let pczt = wallet.build(&payment).unwrap().pczt;
    let derivation = &payment.coins[0].derivations[0];
    let key = derivation.public_key;

    // Everything the wallet wrote between the outpoint and the value.
    let head = [&[0xa0; 32][..], &[1]].concat();
    let before = [&head[..], &[0, 0, 0, 0]].concat();
    let after = |fields: &[u8]| replace_once(&pczt, &before, &[&head, fields].concat());
    let time = varint(500_000_000u32);
    let last = varint(u32::MAX);
    let penultimate = varint(u32::MAX - 1);
    // An explicit final sequence is the same coin.
    accept(&request(&after(&[&[1][..], &last, &[0, 0, 0]].concat())));
    let mut refused = vec![
        ("sequence", after(&[1, 0, 0, 0, 0])),
        (
            "locking sequence",
            after(&[&[1][..], &penultimate, &[0, 0, 0]].concat()),
        ),
        ("time lock", after(&[&[0, 1][..], &time, &[0, 0]].concat())),
        ("height lock", after(&[0, 0, 1, 1, 0])),
        ("script_sig", after(&[0, 0, 0, 1, 1, 0x51])),
    ];
    // Between the script and the key: redeem script, signatures, hash type, one path.
    let before = [&[0, 0, 1, 1][..], &key].concat();
    let between = |fields: &[u8]| replace_once(&pczt, &before, &[fields, &key].concat());
    refused.push(("redeem script", between(&[1, 1, 0x51, 0, 1, 1])));
    let signature = [&[0, 1][..], &key, &[1, 0x30, 1, 1]].concat();
    refused.push(("signature", between(&signature)));
    for hash_type in [2, 3, 0x81] {
        refused.push(("hash type", between(&[0, 0, hash_type, 1])));
    }
    // After the path: four preimage maps and the proprietary one.
    let mut path = derivation.seed_fingerprint.to_vec();
    path.push(5);
    path.extend(derivation.path.iter().flat_map(|step| varint(*step)));
    let before = [&path[..], &[0; 5]].concat();
    for at in 0..5 {
        let mut changed = before.clone();
        changed[path.len() + at] = 1;
        refused.push(("map", replace_once(&pczt, &before, &changed)));
    }
    // A P2SH script, which is shorter.
    let p2sh = [&[23, 0xa9, 20][..], &[3; 20], &[0x87]].concat();
    let script = pczt
        .windows(P2PKH.len())
        .position(|window| window == P2PKH)
        .unwrap();
    let shorter = [&pczt[..script], &p2sh, &pczt[script + 26..]].concat();
    refused.push(("P2SH", shorter));
    for (name, pczt) in refused {
        assert_eq!(
            refusal_for(account(), &request(&pczt)),
            PqError::Unsupported,
            "{name}"
        );
    }
}

#[test]
fn outpoints_and_amounts_are_checked() {
    let wallet = wallet();
    let mut payment = wallet.move_in(2).unwrap();
    for (position, coin) in payment.coins.iter_mut().enumerate() {
        coin.claimed_outpoint = Some(([0xa0 + position as u8; 32], 1));
    }
    let pczt = wallet.build(&payment).unwrap().pczt;
    accept(&request(&pczt));
    // The wallet library will write neither, so edit what it did write.
    for txid in [[0; 32], [0xa0; 32]] {
        let pczt = replace_once(&pczt, &[0xa1; 32], &txid);
        assert_eq!(refusal_for(account(), &request(&pczt)), PqError::Outpoint);
    }

    let mut zero_input = wallet.move_in(2).unwrap();
    zero_input.coins[1].claimed_value = Some(0);
    assert_eq!(refusal(&zero_input), PqError::Amounts);
    let mut zero_output = wallet.move_in(2).unwrap();
    zero_output.outputs.push(returning(0, 0));
    zero_output.outputs[1].value = Some(0);
    assert_eq!(refusal(&zero_output), PqError::Amounts);
    // The output no longer fits in the coin.
    let pczt = wallet.build(&wallet.move_in(1).unwrap()).unwrap().pczt;
    let of = |value| [varint(value), P2PKH.to_vec()].concat();
    let pczt = replace_once(&pczt, &of(COIN_VALUE), &of(COIN_VALUE - 10_001));
    assert_eq!(refusal_for(account(), &request(&pczt)), PqError::Amounts);
}

#[test]
fn one_request_spends_one_bounded_kind_of_coin() {
    let wallet = wallet();
    let mut mixed = wallet.move_in(1).unwrap();
    mixed.inputs.push(wallet.input(0).unwrap());
    assert_eq!(refusal(&mixed), PqError::InputCount);
    assert_eq!(
        refusal(&wallet.move_in(21).unwrap()),
        PqError::ResourceLimit
    );

    let mut many = wallet.move_in(1).unwrap();
    let small = Output {
        value: Some(1_000),
        ..returning(0, 0)
    };
    many.outputs.extend(vec![small; 15]);
    accept(&export(&many));
    many.outputs.push(returning(0, 0));
    assert_eq!(refusal(&many), PqError::ResourceLimit);

    let mut ironwood = wallet.move_in(1).unwrap();
    ironwood.outputs.push(Output {
        to: Receiver::Ironwood,
        value: Some(SEND_VALUE),
        origin: None,
    });
    assert_eq!(refusal(&ironwood), PqError::Unsupported);
}

#[test]
fn funding_comes_with_a_post_quantum_coin_and_with_no_other() {
    let wallet = wallet();
    let spend = wallet.build(&wallet.payment().unwrap()).unwrap();
    let move_in = wallet.build(&wallet.move_in(1).unwrap()).unwrap();
    let testnet = NetworkId::Testnet;
    for (pczt, funding) in [
        (&move_in.pczt, &[&spend.funding[0][..]][..]),
        (&spend.pczt, &[][..]),
    ] {
        let request = request_with(testnet, pczt, funding);
        assert_eq!(refusal_for(account(), &request), PqError::Funding);
    }
    accept(&request_with(testnet, &spend.pczt, &[&spend.funding[0]]));
    accept(&request(&move_in.pczt));
}

#[test]
fn other_networks_accounts_and_expiries_are_refused() {
    let wallet = wallet();
    let payment = wallet.move_in(1).unwrap();
    let pczt = wallet.build(&payment).unwrap().pczt;
    let testnet = account();
    let mainnet = PqAccount {
        network: NetworkId::Mainnet,
        ..testnet
    };
    let approved = accept(&request(&pczt)).hash();
    for (account, network) in [
        (mainnet, NetworkId::Mainnet),
        (mainnet, NetworkId::Testnet),
        (testnet, NetworkId::Mainnet),
    ] {
        let request = request_with(network, &pczt, &[]);
        assert_eq!(refusal_for(account, &request), PqError::WrongNetwork);
        // A genuine Testnet approval does not carry over.
        assert_eq!(
            sign(wallet.seed(), account, &request, approved).unwrap_err(),
            PqError::WrongNetwork
        );
    }
    let (producer, _) = selected(NetworkId::Mainnet);
    let foreign = producer.build(&producer.move_in(1).unwrap()).unwrap();
    assert_eq!(
        refusal_for(testnet, &request(&foreign.pczt)),
        PqError::WrongNetwork
    );
    let expiry = varint(EXPIRY_HEIGHT);

    let other = PqAccount {
        commitment: AccountCommitment::new([8; 32]),
        ..testnet
    };
    assert_eq!(refusal_for(other, &request(&pczt)), PqError::WrongAccount);

    for (height, expected) in [
        (0, PqError::ExpiryOutOfRange),
        (500_000_000, PqError::ExpiryOutOfRange),
        (TESTNET_NU8 - 1, PqError::ExpiresBeforeActivation),
    ] {
        let expiring = replace_once(&pczt, &expiry, &varint(height));
        assert_eq!(refusal_for(testnet, &request(&expiring)), expected);
    }
    // Both bounds are inclusive.
    for height in [TESTNET_NU8, 499_999_999] {
        let expiring = replace_once(&pczt, &expiry, &varint(height));
        assert!(review(testnet, &request(&expiring)).is_ok(), "{height}");
    }
}

#[test]
fn a_move_in_with_a_lock_time_or_a_burn_is_refused() {
    // Signing uses lock time 0 and no burn, so neither may reach it.
    let wallet = wallet();
    let unsigned = wallet.build(&wallet.move_in(1).unwrap()).unwrap();
    let pczt = &unsigned.pczt;
    // The global from the expiry: the fee, the burn, Testnet's coin type and the
    // modifiable flags.
    let global = |burn: u8| {
        [
            varint(EXPIRY_HEIGHT),
            varint(unsigned.fee),
            vec![burn, 1, 0],
        ]
        .concat()
    };
    let burnt = replace_once(pczt, &global(0), &global(1));
    assert_eq!(
        refusal_for(account(), &request(&burnt)),
        PqError::Unsupported
    );
    // A lock time, in place of none or of zero.
    let unlocked = [&[0][..], &global(0)].concat();
    let unlocked = if pczt.windows(unlocked.len()).any(|w| w == unlocked) {
        unlocked
    } else {
        [&[1, 0][..], &global(0)].concat()
    };
    let locked = [&[1, 5][..], &global(0)].concat();
    let locked = replace_once(pczt, &unlocked, &locked);
    assert_eq!(
        refusal_for(account(), &request(&locked)),
        PqError::Unsupported
    );
}

#[test]
fn an_approval_signs_only_the_request_it_reviewed() {
    let wallet = wallet();
    let payment = wallet.move_in(2).unwrap();
    let original = export(&payment);
    let approved = accept(&original).hash();
    assert_eq!(approved, accept(&original).hash());

    let mut change = payment.clone();
    change.outputs.push(returning(0, 0));
    let mut fewer = payment;
    fewer.coins.pop();
    let pczt = |payment: &Payment| wallet.build(payment).unwrap().pczt;
    let renamed = PqTransparentRequest::new(
        RequestId::new([10; 32]),
        NetworkId::Testnet,
        COMMITMENT,
        original.pczt(),
        &[],
    );
    for other in [
        request(&pczt(&change)),
        request(&pczt(&fewer)),
        renamed.unwrap(),
    ] {
        accept(&other);
        assert_eq!(
            sign(wallet.seed(), account(), &other, approved).unwrap_err(),
            PqError::ReviewChanged
        );
    }
    // Another seed refuses the approved request itself.
    assert_eq!(
        sign(other_wallet().seed(), account(), &original, approved).unwrap_err(),
        PqError::KeyOrigin
    );
}

#[test]
fn no_mutated_request_matches_the_original_approval() {
    let wallet = wallet();
    let mut payment = wallet.move_in(2).unwrap();
    payment.outputs.push(returning(0, 1));
    let pczt = wallet.build(&payment).unwrap().pczt;
    let original = accept(&request(&pczt)).hash();
    for length in 1..pczt.len() {
        assert!(review(account(), &request(&pczt[..length])).is_err());
    }
    for at in 0..pczt.len() {
        for bit in 0..8 {
            let mut changed = pczt.clone();
            changed[at] ^= 1 << bit;
            if let Ok(review) = review(account(), &request(&changed)) {
                assert_ne!(review.hash(), original, "{at}");
            }
        }
    }
}
