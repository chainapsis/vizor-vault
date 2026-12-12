//! Explicitly public synthetic wallet vectors; no real funds or credentials.
mod common;

use common::{COMMITMENT, accept, account, wallet};
use vault_pq::{PqAction, PqError, sign};
use vault_protocol::{NetworkId, RequestId, ReviewHash, pq_transparent::PqTransparentRequest};
use vault_test_host::pq_wallet::{COIN_VALUE, Output, SEND_VALUE, Unsigned};

fn export(unsigned: &Unsigned) -> PqTransparentRequest {
    let funding: Vec<&[u8]> = unsigned.funding.iter().map(Vec::as_slice).collect();
    PqTransparentRequest::new(
        RequestId::new([9; 32]),
        NetworkId::Testnet,
        COMMITMENT,
        &unsigned.pczt,
        &funding,
    )
    .unwrap()
}

#[test]
fn approval_of_the_old_scope_zero_return_policy_is_refused() {
    let wallet = wallet();
    let unsigned = wallet.build(&wallet.payment().unwrap()).unwrap();
    // Captured from this exact public fixture on the parent 0f6870f9a policy.
    let old = ReviewHash::new([
        130, 192, 235, 38, 238, 157, 87, 142, 191, 226, 70, 243, 162, 74, 83, 247, 4, 105, 56, 221,
        231, 136, 135, 169, 65, 149, 35, 180, 242, 78, 177, 212,
    ]);
    assert!(matches!(
        sign(wallet.seed(), account(), &export(&unsigned), old),
        Err(PqError::ReviewChanged)
    ));
}

#[test]
fn a_scope_zero_own_key_payment_leaves_the_account_in_review() {
    let wallet = wallet();
    let unsigned = wallet.build(&wallet.payment().unwrap()).unwrap();
    let review = accept(&export(&unsigned));
    assert!(!review.outputs()[1].stays_in_account());
    assert_eq!(review.action(), PqAction::Send);
    assert_eq!(review.recipient_count(), 2);
    assert_eq!(review.headline_value(), COIN_VALUE - unsigned.fee);
    assert_eq!(review.kept_value(), 0);
    assert_eq!(review.total_leaving(), COIN_VALUE);
}

#[test]
fn a_move_in_pays_its_own_address_and_only_proven_transparent_return_is_kept() {
    let wallet = wallet();
    let mut payment = wallet.move_in(2).unwrap();
    payment.outputs.push(Output {
        to: wallet.own_address(0, 1).unwrap(),
        value: Some(SEND_VALUE),
        origin: None,
    });
    let unsigned = wallet.build(&payment).unwrap();
    let review = accept(&export(&unsigned));
    assert_eq!(review.action(), PqAction::MoveIn);
    assert!(!review.outputs()[1].stays_in_account());
    assert_eq!(review.recipient_count(), 1);
    assert_eq!(review.kept_value(), SEND_VALUE);
    assert_eq!(review.total_leaving(), 2 * COIN_VALUE - SEND_VALUE);
}
