//! A post-quantum coin to an owned balance or another wallet: request to signature to
//! completed transaction, and every refusal. Each refusal is asserted for review and,
//! separately, for signing.

use vault_core::bonsai::{
    PqAccount, PqAction, PqError, PqOutputKind, PqOutputRole, PqSpend, review, sign,
};
use vault_protocol::{
    NetworkId, RequestId, ReviewHash,
    pq_transparent::{PqTransparentRequest, PqTransparentResponse},
};
use vault_test_host::pq_wallet::{
    COIN_VALUE, Derivation, NOTE_RHO, Output, Payment, Receiver, SEND_VALUE, Unsigned,
};
use zip32::Scope;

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

/// Approves what review shows, signs it, and has upstream complete the transaction.
fn completed(unsigned: &Unsigned) -> Vec<u8> {
    completed_for(wallet().seed(), account(), unsigned)
}

fn completed_for(seed: &[u8], account: PqAccount, unsigned: &Unsigned) -> Vec<u8> {
    let request = envelope(&account, unsigned);
    let approved = review(account, &request).unwrap().hash();
    let response = sign(seed, account, &request, approved).unwrap();
    // Everything crosses as encoded bytes.
    let response = PqTransparentResponse::decode(&response.encode().unwrap()).unwrap();
    response.verify_binding(&request).unwrap();
    assert!(response.transparent_signatures().is_empty());
    let [signature] = response.signatures() else {
        panic!("one signature");
    };
    unsigned
        .complete(&[(signature.input_index(), signature.signature())])
        .unwrap()
}

fn pay(to: Receiver, value: Option<u64>) -> Output {
    Output {
        to,
        value,
        origin: None,
    }
}

/// The wallet's own shielding, and where its PCZT states the address it pays. The other
/// fields of the action are at fixed distances from there.
fn shielding() -> (Unsigned, usize) {
    let payment = wallet().shield().unwrap();
    let Receiver::IronwoodAddress(address) = payment.outputs[0].to else {
        panic!("shielded");
    };
    let unsigned = wallet().build(&payment).unwrap();
    let at = find(&unsigned.pczt, &address);
    (unsigned, at)
}

#[test]
fn mainnet_move_out_proves_the_path_and_shielding_returns_a_scannable_note() {
    let (wallet, account) = selected(NetworkId::Mainnet);
    let mut payment = wallet.move_out(1, 3).unwrap();
    let unsigned = wallet.build(&payment).unwrap();
    let shown = review(account, &envelope(&account, &unsigned)).unwrap();
    assert_eq!(shown.outputs()[0].kind(), PqOutputKind::TransparentChange);
    assert!(shown.outputs()[0].address().starts_with("t1"));
    assert!(
        completed_for(wallet.seed(), account, &unsigned) == wallet.sign_itself(&unsigned).unwrap()
    );
    payment.paths[0].1.path[1] = HARDENED | 1;
    let wrong = envelope(&account, &wallet.build(&payment).unwrap());
    assert_eq!(review(account, &wrong).unwrap_err(), PqError::KeyOrigin);
    assert_eq!(
        sign(wallet.seed(), account, &wrong, shown.hash()).unwrap_err(),
        PqError::KeyOrigin
    );

    let shield = wallet.shield().unwrap();
    let unsigned = wallet.build(&shield).unwrap();
    let request = envelope(&account, &unsigned);
    let shown = review(account, &request).unwrap();
    let output = &shown.outputs()[0];
    assert_eq!(output.kind(), PqOutputKind::Shielded);
    assert!(output.address().starts_with("u1"));
    assert_eq!(output.value(), COIN_VALUE - unsigned.fee);
    let transaction = completed_for(wallet.seed(), account, &unsigned);
    let mut no_memo = [0; 512];
    no_memo[0] = 0xf6;
    assert!(
        wallet.received(&transaction).unwrap() == [(shield.outputs[0].to, output.value(), no_memo)]
    );
    let (_, test) = selected(NetworkId::Testnet);
    let wrong_view = PqAccount {
        orchard_viewing_key: test.orchard_viewing_key,
        ..account
    };
    let foreign = review(wrong_view, &request).unwrap();
    assert_eq!(foreign.outputs()[0].role(), PqOutputRole::Recipient);
    assert_eq!(foreign.kept_value(), 0);
    assert_ne!(shown.hash(), foreign.hash());
}

#[test]
fn an_own_transparent_address_is_proven_and_shown_as_ours() {
    let wallet = wallet();
    for (scope, child) in [(0, 0), (1, 3), (2, 9), (0, 1_000)] {
        let payment = wallet.move_out(scope, child).unwrap();
        let unsigned = wallet.build(&payment).unwrap();
        let review = accept(&export(&unsigned));
        assert_eq!(review.spend(), PqSpend::PqCoins { inputs: 1 });
        assert_eq!(review.fee(), unsigned.fee);
        assert!(!review.fee_above_standard());
        assert!(!review.change_index_unusual());
        let [output] = review.outputs() else {
            panic!("one output");
        };
        // Proven, so it needs no claim.
        assert_eq!(output.kind(), PqOutputKind::TransparentChange);
        assert!(output.stays_in_account() && !output.is_claimed_own_key());
        assert!(output.address().starts_with("tm"));
        assert_eq!(output.value(), COIN_VALUE - unsigned.fee);
        assert_eq!(completed(&unsigned), wallet.sign_itself(&unsigned).unwrap());

        // Without its path the same address is a recipient.
        let unproven = Payment {
            paths: vec![],
            ..payment
        };
        let unproven = accept(&export(&wallet.build(&unproven).unwrap()));
        assert_eq!(unproven.outputs()[0].kind(), PqOutputKind::Transparent);
        assert_eq!(unproven.outputs()[0].address(), output.address());
        assert!(!unproven.outputs()[0].stays_in_account());
        assert_ne!(unproven.hash(), review.hash());
    }
}

#[test]
fn a_distant_own_transparent_address_gets_a_warning() {
    let wallet = wallet();
    for scope in 0..3 {
        for child in [1_001, HARDENED - 1] {
            let payment = wallet.move_out(scope, child).unwrap();
            let unsigned = wallet.build(&payment).unwrap();
            assert!(accept(&export(&unsigned)).change_index_unusual());
            completed(&unsigned);
        }
    }
}

#[test]
fn a_false_transparent_path_is_refused() {
    type Edit = fn(&mut Derivation);
    let origin = PqError::KeyOrigin;
    let cases: [(&str, Edit, PqError); 11] = [
        ("another seed", |d| d.seed_fingerprint[0] ^= 1, origin),
        ("purpose", |d| d.path[0] += 1, origin),
        ("plain purpose", |d| d.path[0] -= HARDENED, origin),
        ("Mainnet", |d| d.path[1] = 133 | HARDENED, origin),
        ("account", |d| d.path[2] += 1, origin),
        ("scope", |d| d.path[3] = 3, origin),
        ("hardened scope", |d| d.path[3] |= HARDENED, origin),
        ("hardened child", |d| d.path[4] |= HARDENED, origin),
        ("long path", |d| d.path.push(0), origin),
        // The key at the path is not the listed one.
        ("child", |d| d.path[4] += 1, PqError::NotOwned),
        (
            "key",
            |d| d.public_key = wallet().derivation(0, 5).unwrap().public_key,
            PqError::NotOwned,
        ),
    ];
    let wallet = wallet();
    for (name, change, expected) in cases {
        let mut payment = wallet.move_out(0, 0).unwrap();
        change(&mut payment.paths[0].1);
        assert_eq!(refusal(&payment), expected, "{name}");
    }

    // A true path on an address that is not its key's: a stranger's, and another of ours.
    let stranger = other_wallet();
    for to in [
        Receiver::P2pkh,
        Receiver::P2sh,
        stranger.own_address(0, 0).unwrap(),
        wallet.own_address(0, 1).unwrap(),
    ] {
        let mut payment = wallet.move_out(0, 0).unwrap();
        payment.outputs[0].to = to;
        assert_eq!(refusal(&payment), PqError::NotOwned, "{to:?}");
    }
    // A stranger's address and path, under its own seed and under ours.
    let mut payment = wallet.move_out(0, 0).unwrap();
    payment.outputs[0].to = stranger.own_address(0, 0).unwrap();
    payment.paths[0].1 = stranger.derivation(0, 0).unwrap();
    assert_eq!(refusal(&payment), origin);
    payment.paths[0].1.seed_fingerprint = account().seed_fingerprint;
    assert_eq!(refusal(&payment), PqError::NotOwned);

    // Two paths, one of them true.
    let mut payment = wallet.move_out(0, 0).unwrap();
    payment.paths.push((0, wallet.derivation(0, 1).unwrap()));
    assert_eq!(refusal(&payment), PqError::Unsupported);
    // A move-in proves its change another way.
    let mut move_in = wallet.move_in(1).unwrap();
    move_in
        .outputs
        .push(pay(wallet.own_address(0, 0).unwrap(), Some(SEND_VALUE)));
    move_in.paths = vec![(0, wallet.derivation(0, 0).unwrap())];
    assert_eq!(refusal(&move_in), PqError::Unsupported);
}

#[test]
fn only_verified_returns_stay_and_external_pq_own_payments_leave() {
    let wallet = wallet();
    // A recipient, then our own address, then change back to the spent key.
    let mut payment = wallet.payment().unwrap();
    let own = pay(wallet.own_address(0, 4).unwrap(), Some(SEND_VALUE / 2));
    payment.outputs.insert(1, own);
    payment.paths = vec![(1, wallet.derivation(0, 4).unwrap())];
    let unsigned = wallet.build(&payment).unwrap();
    let review = accept(&export(&unsigned));
    let shown: Vec<_> = review
        .outputs()
        .iter()
        .map(|output| (output.kind(), output.stays_in_account()))
        .collect();
    assert_eq!(
        shown,
        [
            (PqOutputKind::Transparent, false),
            (PqOutputKind::TransparentChange, true),
            (PqOutputKind::PqTransparent, false),
        ]
    );
    assert_eq!(completed(&unsigned), wallet.sign_itself(&unsigned).unwrap());
    // The path on the recipient instead.
    payment.paths[0].0 = 0;
    assert_eq!(refusal(&payment), PqError::NotOwned);
}

#[test]
fn an_approval_covers_whose_address_it_is() {
    let wallet = wallet();
    let payment = wallet.move_out(0, 0).unwrap();
    let unproven = Payment {
        paths: vec![],
        ..payment.clone()
    };
    let [proven, unproven] =
        [payment, unproven].map(|payment| export(&wallet.build(&payment).unwrap()));
    for (approved, signed) in [(&proven, &unproven), (&unproven, &proven)] {
        let approved = accept(approved).hash();
        assert_eq!(
            sign(wallet.seed(), account(), signed, approved).unwrap_err(),
            PqError::ReviewChanged
        );
    }
}

#[test]
fn an_own_shielded_address_is_proven_and_shown_as_ours() {
    let wallet = wallet();
    let mut no_memo = [0; 512];
    no_memo[0] = 0xf6;
    // The first is where the wallet's own shielding pays.
    for (scope, index) in [
        (Scope::Internal, 0),
        (Scope::External, 0),
        (Scope::Internal, 7),
        (Scope::External, u32::MAX),
    ] {
        let to = wallet.own_shielded(scope, index).unwrap();
        let mut payment = wallet.shield().unwrap();
        payment.outputs[0].to = to;
        let unsigned = wallet.build(&payment).unwrap();
        let review = accept(&export(&unsigned));
        assert_eq!(review.spend(), PqSpend::PqCoins { inputs: 1 });
        // The coin, then two Ironwood actions.
        assert_eq!(unsigned.fee, 60_000);
        assert_eq!(review.fee(), unsigned.fee);
        assert!(!review.fee_above_standard());
        let [output] = review.outputs() else {
            panic!("one output");
        };
        assert_eq!(output.kind(), PqOutputKind::Shielded);
        assert!(output.stays_in_account() && !output.is_claimed_own_key());
        assert!(output.address().starts_with("utest1"));
        assert_eq!(output.value(), COIN_VALUE - unsigned.fee);

        // Upstream accepts every signature, and a scan finds the note.
        let transaction = completed(&unsigned);
        assert_eq!(
            wallet.received(&transaction).unwrap(),
            [(to, output.value(), no_memo)]
        );
    }
}

#[test]
fn shielding_beside_other_outputs_is_reviewed_in_full() {
    let wallet = wallet();
    let mut payment = wallet.payment().unwrap();
    payment.outputs[1].value = Some(100_000);
    let to = wallet.own_shielded(Scope::Internal, 0).unwrap();
    payment.outputs.push(pay(to, None));
    let unsigned = wallet.build(&payment).unwrap();
    let shown = accept(&export(&unsigned));
    let kinds: Vec<_> = shown
        .outputs()
        .iter()
        .map(|output| (output.kind(), output.stays_in_account()))
        .collect();
    assert_eq!(
        kinds,
        [
            (PqOutputKind::Transparent, false),
            (PqOutputKind::PqTransparent, false),
            (PqOutputKind::Shielded, true),
        ]
    );
    let shielded = shown.outputs()[2].value();
    assert_eq!(shielded, COIN_VALUE - SEND_VALUE - 100_000 - unsigned.fee);
    let received = wallet.received(&completed(&unsigned)).unwrap();
    assert_eq!((received[0].0, received[0].1), (to, shielded));

    // One more zatoshi of fee, out of the payment.
    assert!(!shown.fee_above_standard());
    let of = |value| [varint(value), vec![25, 0x76, 0xa9, 20]].concat();
    let pczt = replace_once(&unsigned.pczt, &of(SEND_VALUE), &of(SEND_VALUE - 1));
    let pczt = with_fee_plus_one(&pczt, unsigned.fee);
    // The original dummy signatures no longer authorize the changed effects.
    assert_eq!(
        refusal_for(&request(&pczt, &unsigned.funding)),
        PqError::Malformed
    );
    payment.outputs[0].value = Some(SEND_VALUE - 1);
    let revised = wallet.build_with_fee(&payment, unsigned.fee + 1).unwrap();
    let shown = accept(&export(&revised));
    assert_eq!(shown.fee(), unsigned.fee + 1);
    assert!(shown.fee_above_standard());
}

#[test]
fn external_ironwood_payment_is_reviewed_signed_and_received() {
    use zcash_address::unified::{self, Encoding, Revision, Uitem};
    use zcash_protocol::consensus::NetworkType;

    let wallet = wallet();
    let other = other_wallet();
    let to = other.own_shielded(Scope::External, 0).unwrap();
    let Receiver::IronwoodAddress(raw) = to else {
        panic!("Ironwood")
    };
    let address = unified::Address::try_from_items(
        Revision::R0,
        vec![Uitem::Data(unified::Receiver::Orchard(raw))],
    )
    .unwrap()
    .encode(&NetworkType::Test);
    let mut payment = wallet.shield().unwrap();
    payment.outputs[0].to = to;
    let unsigned = wallet.build(&payment).unwrap();
    let shown = accept(&export(&unsigned));
    assert_eq!(shown.action(), PqAction::Send);
    assert_eq!(shown.recipient_count(), 1);
    let [paid] = shown.outputs() else {
        panic!("one recipient")
    };
    assert_eq!(paid.kind(), PqOutputKind::ShieldedPayment);
    assert_eq!(paid.role(), PqOutputRole::Recipient);
    assert_eq!(paid.address(), address);
    assert_eq!(paid.value(), COIN_VALUE - unsigned.fee);
    assert_eq!(shown.headline_value(), paid.value());
    assert_eq!(shown.total_leaving(), COIN_VALUE);
    let mut empty = [0; 512];
    empty[0] = 0xf6;
    assert_eq!(
        other.received(&completed(&unsigned)).unwrap(),
        [(to, paid.value(), empty)]
    );
}

#[test]
fn ironwood_policy_binds_send_approval_to_the_reviewed_payment() {
    use sha2::{Digest, Sha256};

    let wallet = wallet();
    let other = other_wallet();
    let mut payment = wallet.shield().unwrap();
    payment.outputs[0].to = other.own_shielded(Scope::External, 0).unwrap();
    let unsigned = wallet.build(&payment).unwrap();
    let request = export(&unsigned);
    let send = accept(&request);
    assert_eq!(send.action(), PqAction::Send);
    let [paid] = send.outputs() else {
        panic!("one payment")
    };
    assert_eq!(paid.role(), PqOutputRole::Recipient);

    // Hold the request bytes and signature digest fixed. Only the viewing
    // key changes which role the verifier proves for this same output.
    let shielding = review(
        PqAccount {
            orchard_viewing_key: other.orchard_viewing_key().unwrap(),
            ..account()
        },
        &request,
    )
    .unwrap();
    assert_eq!(shielding.action(), PqAction::Shielding);
    assert_eq!(shielding.outputs()[0].role(), PqOutputRole::VerifiedReturn);
    assert_eq!(shielding.outputs()[0].address(), paid.address());
    assert_eq!(shielding.outputs()[0].value(), paid.value());
    assert_ne!(shielding.hash(), send.hash());
    assert_eq!(
        sign(wallet.seed(), account(), &request, shielding.hash()).unwrap_err(),
        PqError::ReviewChanged
    );

    // Independently encode the protocol's single-input, single-recipient
    // preimage. A request digest alone would not bind the review policy.
    let params = vault_core::consensus_parameters::network_parameters(NetworkId::Testnet);
    let mut pczt = pczt::v3::Pczt::parse(request.pczt(), &params, TESTNET_NU8.into()).unwrap();
    let mut digests = Vec::new();
    pczt.sign_bonsai::<()>(|input| {
        digests.push(*input.digest());
        Ok(None)
    })
    .unwrap();
    let [digest] = digests.as_slice() else {
        panic!("one input")
    };
    let amount = COIN_VALUE - unsigned.fee;
    let address = paid.address().as_bytes();
    let expected = Sha256::new()
        .chain_update(vault_protocol::hash_domains::PQ_REVIEW)
        .chain_update(request.request_digest().as_bytes())
        .chain_update([1]) // PQ coins
        .chain_update(1u32.to_be_bytes())
        .chain_update(digest)
        .chain_update(COIN_VALUE.to_be_bytes())
        .chain_update(unsigned.fee.to_be_bytes())
        .chain_update(payment.expiry_height.to_be_bytes())
        .chain_update([0]) // Send
        .chain_update(amount.to_be_bytes())
        .chain_update(1u32.to_be_bytes()) // recipient count
        .chain_update(0u64.to_be_bytes()) // kept
        .chain_update(COIN_VALUE.to_be_bytes()) // total leaving
        .chain_update(1u32.to_be_bytes()) // output count
        .chain_update([6, 0]) // external Ironwood, recipient
        .chain_update(amount.to_be_bytes())
        .chain_update((address.len() as u32).to_be_bytes())
        .chain_update(address)
        .finalize();
    assert_eq!(send.hash(), ReviewHash::new(expected.into()));
    sign(wallet.seed(), account(), &request, send.hash()).unwrap();
}

#[test]
fn ironwood_policy_rejects_substituted_recipient_value_or_rseed() {
    let wallet = wallet();
    let other = other_wallet();
    let mut payment = wallet.shield().unwrap();
    let receiver = |index| {
        let Receiver::IronwoodAddress(raw) = other.own_shielded(Scope::External, index).unwrap()
        else {
            panic!("Ironwood")
        };
        raw
    };
    let raw = receiver(0);
    payment.outputs[0].to = Receiver::IronwoodAddress(raw);
    let unsigned = wallet.build(&payment).unwrap();
    let approved = accept(&export(&unsigned)).hash();

    // Preserve the committed ciphertext. Change only the explicit output
    // fields, using a different valid receiver and a same-width value.
    let value = COIN_VALUE - unsigned.fee;
    let at = find(&unsigned.pczt, &raw);
    let value_at = at + raw.len() + 1;
    let rseed_at = value_at + varint(value).len() + 1;
    let mut changed_value = unsigned.pczt.clone();
    changed_value[value_at..rseed_at - 1].copy_from_slice(&varint(value - 1));
    let mut changed_rseed = unsigned.pczt.clone();
    changed_rseed[rseed_at] ^= 1;
    for bytes in [
        replace_once(&unsigned.pczt, &raw, &receiver(1)),
        changed_value,
        changed_rseed,
    ] {
        let altered = request(&bytes, &unsigned.funding);
        assert_eq!(
            review(account(), &altered).unwrap_err(),
            PqError::Unsupported
        );
        assert_eq!(
            sign(wallet.seed(), account(), &altered, approved).unwrap_err(),
            PqError::Unsupported
        );
    }
}

#[test]
fn external_ironwood_rejects_mismatched_ciphertext_and_hidden_memo() {
    let mut payment = wallet().shield().unwrap();
    let to = other_wallet().own_shielded(Scope::External, 0).unwrap();
    payment.outputs[0].to = to;
    let unsigned = wallet().build(&payment).unwrap();
    let Receiver::IronwoodAddress(raw) = to else {
        panic!("Ironwood")
    };
    let at = find(&unsigned.pczt, &raw);
    // The same wire offsets as a_misstated_bundle_is_refused.
    for offset in [728, 696, 662, 610, 83] {
        let mut pczt = unsigned.pczt.clone();
        pczt[at - offset] ^= 1;
        assert_eq!(
            refusal_for(&request(&pczt, &unsigned.funding)),
            PqError::Unsupported
        );
    }
    payment.memo = b"hidden".to_vec();
    assert_eq!(refusal(&payment), PqError::Unsupported);
}

#[test]
fn external_ironwood_counts_only_verified_change_as_kept() {
    let wallet = wallet();
    let other = other_wallet();
    let to = other.own_shielded(Scope::External, 0).unwrap();
    let mut payment = wallet.shield().unwrap();
    payment.outputs.push(pay(to, Some(SEND_VALUE)));
    let unsigned = wallet.build(&payment).unwrap();
    let shown = accept(&export(&unsigned));
    let change = COIN_VALUE - SEND_VALUE - unsigned.fee;
    assert_eq!(shown.action(), PqAction::Send);
    assert_eq!(shown.recipient_count(), 1);
    assert_eq!(shown.headline_value(), SEND_VALUE);
    assert_eq!(shown.kept_value(), change);
    assert_eq!(shown.total_leaving(), SEND_VALUE + unsigned.fee);
    assert_eq!(shown.outputs().len(), 2);
    for output in shown.outputs() {
        if output.stays_in_account() {
            assert_eq!(output.kind(), PqOutputKind::Shielded);
            assert_eq!(output.value(), change);
        } else {
            assert_eq!(output.kind(), PqOutputKind::ShieldedPayment);
            assert_eq!(output.value(), SEND_VALUE);
        }
    }
    let tx = completed(&unsigned);
    assert_eq!(wallet.received(&tx).unwrap()[0].1, change);
    assert_eq!(other.received(&tx).unwrap()[0].1, SEND_VALUE);
}

#[test]
fn two_external_recipients_with_ironwood_are_refused() {
    let wallet = wallet();
    let other = other_wallet();
    let mut payment = wallet.shield().unwrap();
    payment.outputs[0].to = other.own_shielded(Scope::External, 0).unwrap();
    for second in [
        other.own_shielded(Scope::External, 1).unwrap(),
        Receiver::P2pkh,
    ] {
        payment.outputs.push(pay(second, Some(SEND_VALUE)));
        assert_eq!(refusal(&payment), PqError::MultipleExternalRecipients);
        payment.outputs.pop();
    }
}

#[test]
fn shielding_is_bounded_to_two_actions() {
    let wallet = wallet();
    let own = |index| wallet.own_shielded(Scope::External, index).unwrap();
    // Two of ours fill the two actions.
    let mut payment = wallet.shield().unwrap();
    payment.outputs.push(pay(own(0), Some(SEND_VALUE)));
    let unsigned = wallet.build(&payment).unwrap();
    assert_eq!(accept(&export(&unsigned)).outputs().len(), 2);
    assert_eq!(wallet.received(&completed(&unsigned)).unwrap().len(), 2);
    payment.outputs.push(pay(own(1), Some(SEND_VALUE)));
    assert_eq!(refusal(&payment), PqError::ResourceLimit);
}

#[test]
fn a_bundle_that_does_not_only_shield_is_refused() {
    let wallet = wallet();
    // A memo that the review would not show, even an empty text.
    for memo in [vec![0], b"hi".to_vec(), vec![0xf6, 1], vec![0xff; 512]] {
        let mut payment = wallet.shield().unwrap();
        payment.memo = memo;
        assert_eq!(refusal(&payment), PqError::Unsupported);
    }
    // Nor on a note of ours that holds nothing.
    let own = wallet.own_shielded(Scope::Internal, 0).unwrap();
    let mut payment = wallet.shield().unwrap();
    payment.outputs.push(pay(own, Some(0)));
    accept(&export(&wallet.build(&payment).unwrap()));
    payment.memo = b"hi".to_vec();
    assert_eq!(refusal(&payment), PqError::Unsupported);
    // Nothing of value.
    let mut payment = wallet.move_out(0, 0).unwrap();
    payment.outputs.push(pay(own, Some(0)));
    assert_eq!(refusal(&payment), PqError::Unsupported);
    // A move-in.
    let mut payment = wallet.move_in(1).unwrap();
    payment.outputs.push(pay(own, Some(SEND_VALUE)));
    assert_eq!(refusal(&payment), PqError::Unsupported);
    // More outputs than a review lists, each to this account's own key.
    let mut payment = wallet.shield().unwrap();
    let small = Output {
        origin: Some(wallet.origin(0).unwrap()),
        ..pay(
            Receiver::PqTransparent(wallet.commitment(0).unwrap()),
            Some(1_000),
        )
    };
    payment.outputs.extend(vec![small.clone(); 14]);
    accept(&export(&wallet.build(&payment).unwrap()));
    payment.outputs.push(small);
    assert_eq!(refusal(&payment), PqError::ResourceLimit);
}

#[test]
fn each_shielding_dummy_requires_its_own_identity_and_authorization() {
    let (unsigned, _) = shielding();
    let params = vault_core::consensus_parameters::network_parameters(NetworkId::Testnet);
    let pczt = pczt::v3::Pczt::parse(&unsigned.pczt, &params, TESTNET_NU8.into()).unwrap();
    let bundle = pczt.ironwood_bundle().unwrap().unwrap();
    assert_eq!(bundle.actions().len(), 2);
    let approved = accept(&export(&unsigned)).hash();
    for action in bundle.actions() {
        let spend = action.spend();
        let signature: [u8; 64] = spend.spend_auth_sig().as_ref().unwrap().into();
        let alpha = spend.alpha().as_ref().unwrap().to_bytes();
        let rseed = spend.rseed().as_ref().unwrap().as_bytes();
        for (field, error) in [
            (signature.as_slice(), PqError::Malformed),
            (alpha.as_slice(), PqError::Unsupported),
            (rseed.as_slice(), PqError::Unsupported),
        ] {
            let mut changed = unsigned.pczt.clone();
            changed[find(&unsigned.pczt, field)] ^= 1;
            let changed = request(&changed, &unsigned.funding);
            assert_eq!(review(account(), &changed).err(), Some(error));
            assert_eq!(
                sign(wallet().seed(), account(), &changed, approved).err(),
                Some(error)
            );
        }
    }
}

#[test]
fn a_funded_shielded_spend_is_refused_however_it_is_shown() {
    const NOTE: u64 = 700_000;
    let wallet = wallet();
    let mut payment = wallet.shield().unwrap();
    payment.note = Some(NOTE);
    let unsigned = wallet.build(&payment).unwrap();
    let of = |pczt: &[u8]| refusal_for(&request(pczt, &unsigned.funding));
    // It lacks the signature that the wallet gives a dummy.
    assert_eq!(of(&unsigned.pczt), PqError::Unsupported);

    // Given one. Between it and the value is the address.
    let spent = |value| [varint(value), vec![1], NOTE_RHO.to_vec()].concat();
    let signature = find(&unsigned.pczt, &spent(NOTE)) - 1 - 44 - 1;
    let (before, after) = unsigned.pczt.split_at(signature);
    assert_eq!(after[0], 0);
    let disguised = [before, &[1], &[7; 64], &after[1..]].concat();
    assert_eq!(of(&disguised), PqError::InputCount);
    // And stated to hold nothing, which its value commitment contradicts.
    let hidden = replace_once(&disguised, &spent(NOTE), &spent(0));
    assert_eq!(of(&hidden), PqError::Unsupported);
}

#[test]
fn a_misstated_bundle_is_refused() {
    let (unsigned, address) = shielding();
    let of = |pczt: &[u8]| refusal_for(&request(pczt, &unsigned.funding));
    let value = varint(COIN_VALUE - unsigned.fee).len();
    let after_value = address + 44 + value;
    let end = unsigned.pczt.len();
    let cases = [
        ("dummy key", address - 730),
        ("commitment", address - 728),
        ("ephemeral key", address - 696),
        ("ciphertext length", address - 664),
        ("note ciphertext", address - 662),
        ("memo ciphertext", address - 610),
        ("ciphertext tag", address - 83),
        ("diversifier", address),
        ("transmission key", address + 11),
        ("value", address + 44),
        ("random seed", after_value + 1),
        ("trapdoor", after_value + 38),
        ("flags", end - 70 - value),
        ("note version", end - 35),
        ("proof", end - 34),
        ("binding key", end - 33),
    ];
    for (name, at) in cases {
        let mut pczt = unsigned.pczt.clone();
        pczt[at] ^= 1;
        assert_eq!(of(&pczt), PqError::Unsupported, "{name}");
    }
    // The bundle's balance, then its sign: the fee would not be the one shown.
    for at in [end - 69 - value, end - 69] {
        let mut pczt = unsigned.pczt.clone();
        pczt[at] ^= 1;
        assert_eq!(of(&pczt), PqError::Amounts);
    }
}

#[test]
fn the_signature_covers_all_but_what_the_wallet_adds_later() {
    let (mut unsigned, address) = shielding();
    let wallet = wallet();
    let request = export(&unsigned);
    let approved = accept(&request).hash();
    let response = sign(wallet.seed(), account(), &request, approved).unwrap();
    let signed = [(0, response.signatures()[0].signature())];
    unsigned.complete(&signed).unwrap();

    let original = unsigned.pczt.clone();
    let draft = unsigned.draft.clone();
    let drafted = find(&draft, &original[address..address + 43]);
    // Both ciphertexts, which upstream does not check when it completes a transaction.
    for back in [662, 83, 81, 2] {
        let mut draft = draft.clone();
        draft[drafted - back] ^= 1;
        unsigned.pczt = unsigned.finalize(&draft).unwrap();
        assert!(unsigned.complete(&signed).is_err());
        // It is the signature that is wrong.
        wallet.sign_itself(&unsigned).unwrap();
    }
    // The anchor belongs to the proof, so it can change. No spend here depends on it.
    let end = original.len();
    unsigned.pczt = original;
    unsigned.pczt[end - 67..end - 35].fill(0);
    unsigned.complete(&signed).unwrap();
}

#[test]
fn no_mutated_shielding_matches_the_original_approval() {
    let (unsigned, _) = shielding();
    let (wallet, account) = (wallet(), account());
    let approved = accept(&export(&unsigned)).hash();
    let pczt = &unsigned.pczt;
    for length in (1..pczt.len()).step_by(16) {
        let cut = request(&pczt[..length], &unsigned.funding);
        assert!(review(account, &cut).is_err(), "{length}");
    }
    // Every long field, and every byte of the short ones after the actions.
    for at in (0..pczt.len())
        .step_by(16)
        .chain(pczt.len() - 48..pczt.len())
    {
        let mut changed = pczt.clone();
        changed[at] ^= 1;
        let changed = request(&changed, &unsigned.funding);
        assert!(
            sign(wallet.seed(), account, &changed, approved).is_err(),
            "{at}"
        );
    }
}
