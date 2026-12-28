//! Revision-three fees use transaction byte sizes, including the v7 input record.

use vizor_vault_core::bonsai::PqAccount;
use vizor_vault_test_host::pq_wallet::{Output, Payment, PqWallet, Receiver};

use super::common::*;

fn boundary(wallet: &PqWallet, account: &PqAccount, payment: &Payment, actions: u64) {
    let unsigned = wallet.build(payment).unwrap();
    assert_eq!(
        unsigned.fee,
        actions * 5_000,
        "producer uses the standard rule"
    );
    let expected_fee = actions * 1_000;
    for (fee, above) in [(expected_fee, false), (expected_fee + 1, true)] {
        let built = wallet.build_with_fee(payment, fee).unwrap();
        let validated = validate(wallet, account.network, &built.pczt);
        let review = validated.review();
        assert_eq!(review.fee_zat, fee);
        assert_eq!(review.fee_above_standard(), above);
    }
}

#[test]
fn pq_and_shielding_fee_boundaries_follow_aggregate_input_bytes() {
    for network in NETWORKS {
        let (wallet, account) = selected(network);
        for count in 1..=3 {
            for (mut payment, shielded_actions) in [
                (wallet.payment().unwrap(), 0),
                (wallet.shield().unwrap(), 2),
            ] {
                payment.inputs = (0..count).map(|_| wallet.input(0).unwrap()).collect();
                // One admitted single-key input is 7,903 bytes. Round once, then add Ironwood.
                let actions = (7_903usize * count).div_ceil(800) + shielded_actions;
                boundary(&wallet, &account, &payment, actions as u64);
            }
        }
    }
}

#[test]
fn output_dominated_fees_count_actual_scripts_and_pq_outputs() {
    for network in NETWORKS {
        let (wallet, account) = selected(network);
        // One external recipient; the other outputs pay this account's own key.
        let own = Output {
            to: Receiver::PqTransparent(wallet.commitment(0).unwrap()),
            value: Some(1_234),
            origin: Some(wallet.origin(0).unwrap()),
        };
        for (receiver, output_bytes) in [
            (Receiver::P2sh, 32usize),
            (Receiver::PqTransparent([7; 32]), 42),
        ] {
            let mut payment = wallet.payment().unwrap();
            let change = payment.outputs.pop().unwrap();
            payment.outputs = vec![Output {
                to: receiver,
                value: Some(1_234),
                origin: None,
            }];
            payment.outputs.extend(vec![own.clone(); 14]);
            payment.outputs.push(change);
            let actions = (output_bytes + 14 * 42 + 42).div_ceil(34);
            boundary(&wallet, &account, &payment, actions as u64);
        }
    }
}

#[test]
fn move_in_fee_boundaries_include_the_v7_sighash_record() {
    for network in NETWORKS {
        let (wallet, account) = selected(network);
        for count in [1usize, 2, 20] {
            let mut payment = wallet.move_in(0).unwrap();
            payment.coins = (0..count)
                .map(|position| wallet.coin(0, position as u32).unwrap())
                .collect();
            // Upstream's P2PKH estimate is 150 bytes plus the two-byte v7 sighash record.
            let actions = (152 * count).div_ceil(160).max(2);
            boundary(&wallet, &account, &payment, actions as u64);
        }
    }
}

#[test]
fn multiple_external_payments_preserve_addresses_values_and_fee() {
    for network in NETWORKS {
        let (wallet, _) = selected(network);
        let mut payment = wallet.payment().unwrap();
        let change = payment.outputs.pop().unwrap();
        payment.outputs = vec![
            Output {
                to: Receiver::P2sh,
                value: Some(1234),
                origin: None,
            },
            Output {
                to: Receiver::PqTransparent([7; 32]),
                value: Some(4321),
                origin: None,
            },
            change,
        ];
        let unsigned = wallet.build(&payment).unwrap();
        let spend = validate(&wallet, network, &unsigned.pczt);
        let review = spend.review();
        let external: Vec<_> = review
            .outputs
            .iter()
            .filter(|row| row.role == vizor_vault_core::spend::OutputRole::ExternalPayment)
            .collect();
        assert_eq!(external.len(), 2);
        assert_ne!(external[0].address, external[1].address);
        assert_eq!(external[0].amount_zat, 1234);
        assert_eq!(external[1].amount_zat, 4321);
        assert_eq!(external.iter().map(|row| row.amount_zat).sum::<u64>(), 5555);
        assert_eq!(review.external_payment_zat + review.fee_zat, 1_500_000);
        assert_eq!(review.fee_zat, unsigned.fee);
    }
}
