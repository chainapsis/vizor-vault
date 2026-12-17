//! A linked TEX payment's review fixes the order, roles and both fees that a
//! display shows, so no reader re-derives them from the outputs.

use vault_core::bonsai::{PqAction, PqError, PqOutputKind, PqOutputRole, PqReview, review};
use vault_protocol::NetworkId;
use vault_test_host::pq_wallet::linked_tex::Pair;

use super::common::*;

const NETWORKS: [NetworkId; 2] = [NetworkId::Mainnet, NetworkId::Testnet];

fn linked(pair: &Pair, network: NetworkId, child: &[u8]) -> Result<PqReview, PqError> {
    let (_, account) = selected(network);
    review(account, &pair.request(network, account.commitment, child))
}

/// A first, own-key payments of A next, B's TEX payment last; both fees typed.
fn assert_shape(review: &PqReview) {
    assert_eq!(review.action(), PqAction::TexPayment);
    let fees = review.linked_tex().expect("typed linked TEX fees");
    let outputs = review.outputs();
    let (first, rest) = outputs.split_first().unwrap();
    let (last, middle) = rest.split_last().unwrap();
    assert_eq!(first.kind(), PqOutputKind::Ephemeral);
    assert_eq!(first.role(), PqOutputRole::Intermediate);
    assert!(!first.in_headline(PqAction::TexPayment));
    assert_eq!(first.value(), fees.intermediate());
    for own in middle {
        assert_eq!(own.kind(), PqOutputKind::PqTransparent);
        assert_eq!(own.role(), PqOutputRole::OwnAddressPayment);
        assert!(!own.in_headline(PqAction::TexPayment));
    }
    assert_eq!(last.kind(), PqOutputKind::Transparent);
    assert_eq!(last.role(), PqOutputRole::Recipient);
    assert!(last.in_headline(PqAction::TexPayment));
    assert!(last.address().starts_with("tex"));
    assert_eq!(review.headline_value(), last.value());
    assert_eq!(last.value() + fees.payment_fee(), fees.intermediate());
    assert_eq!(fees.transfer_fee() + fees.payment_fee(), review.fee());
}

#[test]
fn linked_tex_review_fixes_order_roles_and_both_fees() {
    for network in NETWORKS {
        let (wallet, _) = selected(network);
        for with_own_payment in [false, true] {
            let pair = wallet.linked_tex(with_own_payment).unwrap();
            let shown = linked(&pair, network, &pair.child.pczt).unwrap();
            assert_shape(&shown);
            assert_eq!(shown.outputs().len(), if with_own_payment { 3 } else { 2 });
            assert_eq!(shown.linked_tex().unwrap().payment_fee(), pair.child.fee);
            assert_eq!(shown.linked_tex().unwrap().transfer_fee(), pair.parent.fee);
        }
    }
}

#[test]
fn only_a_linked_tex_payment_has_an_intermediate_or_typed_fees() {
    for network in NETWORKS {
        let (wallet, account) = selected(network);
        let standalone = wallet.linked_tex(true).unwrap().parent;
        for unsigned in [
            wallet.build(&wallet.payment().unwrap()).unwrap(),
            wallet.build(&wallet.move_in(1).unwrap()).unwrap(),
            wallet.build(&wallet.move_out(0, 0).unwrap()).unwrap(),
            wallet.build(&wallet.shield().unwrap()).unwrap(),
            standalone,
        ] {
            let shown = review(account, &envelope(&account, &unsigned)).unwrap();
            assert_ne!(shown.action(), PqAction::TexPayment);
            assert!(shown.linked_tex().is_none());
            assert!(shown.outputs().iter().all(|output| {
                output.kind() != PqOutputKind::Ephemeral
                    && output.role() != PqOutputRole::Intermediate
            }));
        }
    }
}

#[test]
fn b_may_spend_all_but_one_zatoshi_of_the_intermediate_as_its_fee() {
    for network in NETWORKS {
        let (wallet, _) = selected(network);
        let pair = wallet.linked_tex(false).unwrap();
        let intermediate = pair.payment.coins[0].value;
        // At the limit B pays one zatoshi and the rest is its fee.
        let at = wallet
            .tex_child(&pair.payment, pair.recipient, intermediate - 1)
            .unwrap();
        let shown = linked(&pair, network, &at.pczt).unwrap();
        assert_shape(&shown);
        assert_eq!(shown.headline_value(), 1);
        assert_eq!(shown.linked_tex().unwrap().payment_fee(), intermediate - 1);
        assert!(shown.fee_above_standard());
        // A fee of the whole intermediate leaves nothing to pay.
        let over = wallet
            .tex_child(&pair.payment, pair.recipient, intermediate)
            .unwrap();
        assert_eq!(
            linked(&pair, network, &over.pczt).unwrap_err(),
            PqError::Amounts
        );
    }
}
