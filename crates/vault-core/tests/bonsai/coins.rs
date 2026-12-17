//! Several post-quantum coins in one payment: request to signatures to completed
//! transaction, and every refusal that one coin cannot show. Each refusal is asserted for
//! review and, separately, for signing.

use vault_core::bonsai::{PqAction, PqError, PqOutputRole, PqSpend, review, sign};
use vault_protocol::{
    NetworkId, RequestId, ReviewHash,
    pq_transparent::{MAX_PQ_PCZT_BYTES, PqTransparentRequest, PqTransparentResponse},
};
use vault_test_host::pq_wallet::{
    COIN_VALUE, Output, Payment, PqWallet, Receiver, SEND_VALUE, Unsigned, without_signatures,
};

use super::common::*;

fn request(pczt: &[u8], funding: &[Vec<u8>]) -> PqTransparentRequest {
    let funding: Vec<&[u8]> = funding.iter().map(Vec::as_slice).collect();
    PqTransparentRequest::new(
        RequestId::new([9; 32]),
        NetworkId::Testnet,
        COMMITMENT,
        pczt,
        &funding,
    )
    .unwrap()
}

fn export(unsigned: &Unsigned) -> PqTransparentRequest {
    request(&unsigned.pczt, &unsigned.funding)
}

/// The refusal, which review and signing must agree on.
fn refusal_for(request: &PqTransparentRequest) -> PqError {
    let reviewed = review(account(), request).unwrap_err();
    let approved = ReviewHash::new([0; 32]);
    let signed = sign(wallet().seed(), account(), request, approved).unwrap_err();
    assert_eq!(reviewed, signed);
    reviewed
}

fn refusal(payment: &Payment) -> PqError {
    refusal_for(&export(&wallet().build(payment).unwrap()))
}

/// The payment, spending coins of these keys and funding transactions instead.
fn spending(coins: &[(u32, u32)], payment: Payment) -> Payment {
    let inputs = coins
        .iter()
        .map(|(key, source)| {
            let mut input = wallet().input(*key).unwrap();
            input.source = *source;
            input
        })
        .collect();
    Payment { inputs, ..payment }
}

/// Has upstream complete the transaction with the response, as encoded bytes.
fn complete(unsigned: &Unsigned, response: &[u8]) -> Vec<u8> {
    let response = PqTransparentResponse::decode(response).unwrap();
    let signatures: Vec<_> = response
        .signatures()
        .iter()
        .map(|value| (value.input_index(), value.signature()))
        .collect();
    unsigned.complete(&signatures).unwrap()
}

#[test]
fn up_to_three_coins_are_signed_together() {
    let wallet = wallet();
    // The key and the funding transaction of each coin.
    let cases: [&[(u32, u32)]; 5] = [
        &[(0, 0)],
        &[(0, 0), (0, 0)],
        &[(0, 0), (1, 1)],
        &[(2, 0), (0, 1), (1, 2)],
        &[(1, 0), (0, 1), (1, 0)],
    ];
    for coins in cases {
        for (payment, shields) in [
            (wallet.payment().unwrap(), false),
            (wallet.move_out(0, 0).unwrap(), false),
            (wallet.shield().unwrap(), true),
        ] {
            let unsigned = wallet.build(&spending(coins, payment)).unwrap();
            let sources = coins.iter().map(|(_, source)| source).max().unwrap() + 1;
            assert_eq!(unsigned.funding.len(), sources as usize);
            let request = PqTransparentRequest::decode(&export(&unsigned).encode().unwrap());
            let request = request.unwrap();
            let review = accept(&request);
            let inputs = coins.len();
            assert_eq!(review.spend(), PqSpend::PqCoins { inputs });
            assert_eq!(review.input_value(), COIN_VALUE * inputs as u64);
            assert_eq!(review.fee(), unsigned.fee);

            let response = sign(wallet.seed(), account(), &request, review.hash()).unwrap();
            let response = response.encode().unwrap();
            assert_eq!(response.len(), [7_890, 15_707, 23_524][inputs - 1]);
            let transaction = complete(&unsigned, &response);
            // The wallet's own signature of a shielded bundle is random.
            if !shields {
                assert_eq!(transaction, wallet.sign_itself(&unsigned).unwrap());
            }
        }
    }
}

#[test]
fn the_fee_warning_starts_above_what_the_wallet_pays() {
    let wallet = wallet();
    let coins = [(0, 0); 3];
    for count in 1..=coins.len() {
        for payment in [wallet.payment().unwrap(), wallet.shield().unwrap()] {
            let payment = spending(&coins[..count], payment);
            let unsigned = wallet.build(&payment).unwrap();
            assert!(!accept(&export(&unsigned)).fee_above_standard(), "{count}");
        }
        let payment = spending(&coins[..count], wallet.payment().unwrap());
        let unsigned = wallet.build(&payment).unwrap();
        let change = COIN_VALUE * count as u64 - SEND_VALUE - unsigned.fee;
        let pczt = replace_once(&unsigned.pczt, &varint(change), &varint(change - 1));
        let pczt = with_fee_plus_one(&pczt, unsigned.fee);
        let dearer = accept(&request(&pczt, &unsigned.funding));
        assert_eq!(dearer.fee(), unsigned.fee + 1);
        assert!(dearer.fee_above_standard(), "{count}");
    }
}

#[test]
fn each_funding_transaction_comes_once_in_the_order_it_is_spent() {
    let wallet = wallet();
    let payment = spending(&[(0, 0), (1, 1), (0, 0)], wallet.payment().unwrap());
    let unsigned = wallet.build(&payment).unwrap();
    let [first, second] = &unsigned.funding[..] else {
        panic!("two funding transactions");
    };
    let elsewhere = spending(&[(0, 7)], wallet.payment().unwrap());
    let unrelated = &wallet.build(&elsewhere).unwrap().funding[0];
    let of = |funding: &[&Vec<u8>]| {
        let funding: Vec<_> = funding.iter().map(|tx| tx.to_vec()).collect();
        request(&unsigned.pczt, &funding)
    };
    accept(&of(&[first, second]));
    let (_, copy) = without_signatures(first).unwrap();
    assert_ne!(*first, copy);
    for funding in [
        &[][..],
        &[first],
        &[second],
        &[second, first],
        &[first, unrelated],
        &[first, second, unrelated],
        &[first, second, first],
        &[first, first, second],
        // The same transaction in other bytes.
        &[first, second, &copy],
        &[&copy, first, second],
    ] {
        assert_eq!(refusal_for(&of(funding)), PqError::Funding);
    }
}

/// A transaction's ID covers no transparent or post-quantum signature, so the wallet can
/// leave out those of a funding transaction, which are most of it.
#[test]
fn a_funding_transaction_needs_no_signatures() {
    let wallet = wallet();
    let first = spending(&[(0, 0), (1, 1), (2, 2)], wallet.payment().unwrap());
    let first = wallet.build(&first).unwrap();
    let spent = wallet.sign_itself(&first).unwrap();
    let (id, shorter) = without_signatures(&spent).unwrap();
    assert!(spent.len() > 23_000);
    assert!(shorter.len() < 500, "{}", shorter.len());

    // Its change, after its one transparent output.
    let mut payment = wallet.payment().unwrap();
    payment.inputs[0].claimed_outpoint = Some((id, 1));
    payment.inputs[0].claimed_value = Some(3 * COIN_VALUE - SEND_VALUE - first.fee);
    let mut unsigned = wallet.build(&payment).unwrap();
    unsigned.funding = vec![spent];
    let mut transactions = vec![];
    for funding in [unsigned.funding[0].clone(), shorter.clone()] {
        let request = request(&unsigned.pczt, &[funding]);
        let approved = accept(&request).hash();
        let response = sign(wallet.seed(), account(), &request, approved).unwrap();
        transactions.push(complete(&unsigned, &response.encode().unwrap()));
    }
    assert_eq!(transactions[0], transactions[1]);

    // What the ID does cover must be true: one zatoshi more is another transaction.
    let value = 3 * COIN_VALUE - SEND_VALUE - first.fee;
    let forged = replace_once(&shorter, &value.to_le_bytes(), &(value + 1).to_le_bytes());
    let mut payment = wallet.payment().unwrap();
    payment.inputs[0].claimed_outpoint = Some((id, 1));
    payment.inputs[0].claimed_value = Some(value + 1);
    let lie = wallet.build(&payment).unwrap().pczt;
    for funding in [forged, shorter] {
        assert_eq!(refusal_for(&request(&lie, &[funding])), PqError::Funding);
    }
}

#[test]
fn every_coin_is_checked_and_not_only_the_first() {
    let wallet = wallet();
    let payment = || spending(&[(0, 0), (1, 1), (2, 1)], wallet.payment().unwrap());
    for at in 0..3 {
        let mut unnamed = payment();
        unnamed.inputs[at].origin = None;
        assert_eq!(refusal(&unnamed), PqError::KeyOrigin, "{at}");

        let mut foreign = payment();
        let other = PqWallet::public("other").unwrap();
        foreign.inputs[at].origin = Some(other.origin(0).unwrap());
        assert_eq!(refusal(&foreign), PqError::KeyOrigin, "{at}");

        let mut lie = payment();
        lie.inputs[at].claimed_value = Some(COIN_VALUE + 1);
        assert_eq!(refusal(&lie), PqError::Funding, "{at}");

        // Our coin under another of our keys, which only the seed can tell.
        let mut misnamed = payment();
        misnamed.inputs[at].origin = Some(wallet.origin(5).unwrap());
        let request = export(&wallet.build(&misnamed).unwrap());
        let approved = accept(&request).hash();
        assert_eq!(
            sign(wallet.seed(), account(), &request, approved).unwrap_err(),
            PqError::NotOwned,
            "{at}"
        );
    }
}

#[test]
fn change_goes_no_higher_than_the_highest_spent_key() {
    let wallet = wallet();
    for coins in [[(0, 0), (2, 0), (1, 0)], [(2, 0), (0, 0), (0, 1)]] {
        for (index, accepted) in [(0, true), (1, true), (2, true), (3, false)] {
            let mut payment = spending(&coins, wallet.payment().unwrap());
            payment.outputs[1].to = Receiver::PqTransparent(wallet.commitment(index).unwrap());
            payment.outputs[1].origin = Some(wallet.origin(index).unwrap());
            let request = export(&wallet.build(&payment).unwrap());
            if accepted {
                assert!(
                    accept(&request).outputs()[1].is_claimed_own_key(),
                    "{index}"
                );
            } else {
                assert_eq!(refusal_for(&request), PqError::KeyOrigin);
            }
        }
    }
}

#[test]
fn paying_an_own_external_key_is_a_send_from_the_pq_source() {
    let wallet = wallet();
    let mut payment = wallet.payment().unwrap();
    payment.outputs.remove(0);
    let review = accept(&export(&wallet.build(&payment).unwrap()));
    assert!(matches!(review.spend(), PqSpend::PqCoins { .. }));
    assert_eq!(review.action(), PqAction::Send);
    assert_eq!(review.outputs()[0].role(), PqOutputRole::OwnAddressPayment);
    assert_eq!(review.headline_value(), COIN_VALUE - review.fee());
    assert_eq!(review.kept_value(), 0);
    assert_eq!(review.total_leaving(), COIN_VALUE);
}

#[test]
fn a_recipient_takes_priority_over_a_shielded_return() {
    let wallet = wallet();
    let mut payment = wallet.shield().unwrap();
    payment
        .outputs
        .insert(0, wallet.payment().unwrap().outputs.remove(0));
    let review = accept(&export(&wallet.build(&payment).unwrap()));
    assert_eq!(review.action(), PqAction::Send);
    assert_eq!(review.headline_value(), SEND_VALUE);
    assert_eq!(review.total_leaving(), SEND_VALUE + review.fee());
    assert_eq!(review.kept_value(), COIN_VALUE - review.total_leaving());
    assert_eq!(review.outputs()[1].role(), PqOutputRole::VerifiedReturn);
    assert!(!review.outputs()[1].in_headline(review.action()));
}

/// The most that a request can hold fits in it.
#[test]
fn the_largest_payment_fits() {
    let wallet = wallet();
    let mut payment = spending(&[(0, 0), (1, 1), (2, 2)], wallet.shield().unwrap());
    let shielded = payment.outputs.remove(0);
    for child in 0..14 {
        payment
            .paths
            .push((child, wallet.derivation(0, 900).unwrap()));
        payment.outputs.push(Output {
            to: wallet.own_address(0, 900).unwrap(),
            value: Some(100_000),
            origin: None,
        });
    }
    payment.outputs.push(shielded);
    let unsigned = wallet.build(&payment).unwrap();
    assert!(
        unsigned.pczt.len() <= MAX_PQ_PCZT_BYTES,
        "{}",
        unsigned.pczt.len()
    );
    let review = accept(&export(&unsigned));
    assert_eq!(review.action(), PqAction::MoveOut);
    assert_eq!(review.headline_value(), review.kept_value());
    assert_eq!(review.total_leaving(), review.fee());
}
