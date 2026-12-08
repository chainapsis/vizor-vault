//! A post-quantum coin to another balance of the same account: request to signature to
//! completed transaction, and every refusal. Each refusal is asserted for review and,
//! separately, for signing.

use vault_pq::{PqAccount, PqError, PqOutputKind, PqReview, PqSpend, review, sign};
use vault_protocol::{
    AccountCommitment, NetworkId, RequestId, ReviewHash,
    pq_transparent::{PqTransparentRequest, PqTransparentResponse},
};
use vault_test_host::pq_wallet::{
    COIN_VALUE, Derivation, Output, Payment, PqWallet, Receiver, SEND_VALUE, Unsigned,
};

const COMMITMENT: AccountCommitment = AccountCommitment::new([7; 32]);
const HARDENED: u32 = 1 << 31;

fn wallet() -> PqWallet {
    PqWallet::public("").unwrap()
}

/// The same public words with a passphrase: another seed.
fn other_wallet() -> PqWallet {
    PqWallet::public("other").unwrap()
}

/// What viewing data says about the wallet's account.
fn account() -> PqAccount {
    PqAccount {
        network: NetworkId::Testnet,
        commitment: COMMITMENT,
        seed_fingerprint: wallet().origin(0).unwrap().seed_fingerprint,
        transparent_account: wallet().account_public_key().unwrap(),
    }
}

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

fn accept(request: &PqTransparentRequest) -> PqReview {
    review(account(), request).unwrap()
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
    let request = export(unsigned);
    let approved = accept(&request).hash();
    let response = sign(wallet().seed(), account(), &request, approved).unwrap();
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

#[test]
fn an_own_transparent_address_is_proven_and_shown_as_ours() {
    let wallet = wallet();
    for (scope, child) in [(0, 0), (1, 3), (2, 9), (0, 1_000)] {
        let payment = wallet.move_out(scope, child).unwrap();
        let unsigned = wallet.build(&payment).unwrap();
        let review = accept(&export(&unsigned));
        assert_eq!(review.spend(), PqSpend::PqCoin);
        assert_eq!(review.fee(), unsigned.fee);
        assert!(!review.fee_above_standard());
        assert!(!review.change_index_unusual());
        let [output] = review.outputs() else {
            panic!("one output");
        };
        // Proven, so it needs no claim.
        assert_eq!(output.kind(), PqOutputKind::TransparentChange);
        assert!(output.stays_in_account() && !output.is_claimed_change());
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
fn only_what_is_proven_or_claimed_ours_stays() {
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
            (PqOutputKind::PqTransparent, true),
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
