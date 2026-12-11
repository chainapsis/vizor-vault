//! Request to signature to completed transaction, and every refusal. Each
//! refusal is asserted for review and, separately, for signing. Only a false
//! ownership claim passes review, which has no seed, and is refused at signing.

use sha2::{Digest as _, Sha256};
use vault_pq::{PqAccount, PqError, PqOutputKind, PqReview, review, sign};
use vault_protocol::{
    AccountCommitment, NetworkId, RequestId, ReviewHash,
    pq_transparent::{PqTransparentRequest, PqTransparentResponse},
};
use vault_test_host::pq_wallet::{
    COIN_VALUE, EXPIRY_HEIGHT, Origin, Output, Payment, PqWallet, Receiver, SEND_VALUE, Unsigned,
};

const COMMITMENT: AccountCommitment = AccountCommitment::new([7; 32]);
/// Testnet NU8 activation: the earliest expiry a post-quantum request may carry.
const TESTNET_NU8: u32 = 4_726_000;

fn wallet() -> PqWallet {
    PqWallet::public("").unwrap()
}

/// What viewing data says about the wallet's account.
fn account() -> PqAccount {
    PqAccount {
        network: NetworkId::Testnet,
        commitment: COMMITMENT,
        seed_fingerprint: wallet().origin(0).unwrap().seed_fingerprint,
        transparent_account: wallet().account_public_key().unwrap(),
        orchard_viewing_key: wallet().orchard_viewing_key().unwrap(),
    }
}

/// The same public words with a passphrase: another seed.
fn other_wallet() -> PqWallet {
    PqWallet::public("other").unwrap()
}

fn request(pczt: &[u8], funding: &[u8]) -> PqTransparentRequest {
    PqTransparentRequest::new(
        RequestId::new([9; 32]),
        NetworkId::Testnet,
        COMMITMENT,
        pczt,
        &[funding],
    )
    .unwrap()
}

fn export(unsigned: &Unsigned) -> PqTransparentRequest {
    request(&unsigned.pczt, &unsigned.funding[0])
}

fn accept(request: &PqTransparentRequest) -> PqReview {
    review(account(), request).unwrap()
}

/// The refusal, which review and signing must agree on.
fn refusal_for(account: PqAccount, request: &PqTransparentRequest) -> PqError {
    let reviewed = review(account, request).unwrap_err();
    let signed = sign(wallet().seed(), account, request, ReviewHash::new([0; 32])).unwrap_err();
    assert_eq!(reviewed, signed);
    reviewed
}

fn refusal(payment: &Payment) -> PqError {
    refusal_for(account(), &export(&wallet().build(payment).unwrap()))
}

/// The refusal of a request whose review is shown and approved.
fn refusal_after_approval(request: &PqTransparentRequest) -> PqError {
    let approved = accept(request).hash();
    sign(wallet().seed(), account(), request, approved).unwrap_err()
}

fn complete(unsigned: &Unsigned, response: &PqTransparentResponse) -> Result<Vec<u8>, String> {
    let signatures: Vec<_> = response
        .signatures()
        .iter()
        .map(|value| (value.input_index(), value.signature()))
        .collect();
    unsigned.complete(&signatures).map_err(|e| e.to_string())
}

fn varint(mut value: u32) -> Vec<u8> {
    let mut bytes = Vec::new();
    while value >= 0x80 {
        bytes.push(value as u8 | 0x80);
        value >>= 7;
    }
    bytes.push(value as u8);
    bytes
}

fn replace_once(bytes: &[u8], from: &[u8], to: &[u8]) -> Vec<u8> {
    let mut at = bytes
        .windows(from.len())
        .enumerate()
        .filter(|(_, window)| *window == from)
        .map(|(position, _)| position);
    let position = at.next().expect("pattern present");
    assert_eq!(at.next(), None, "pattern is unique");
    [&bytes[..position], to, &bytes[position + from.len()..]].concat()
}

#[test]
fn the_wallet_completes_the_transaction_it_would_have_signed_itself() {
    let wallet = wallet();
    let unsigned = wallet.build(&wallet.payment().unwrap()).unwrap();
    // Everything crosses as encoded bytes.
    let request = PqTransparentRequest::decode(&export(&unsigned).encode().unwrap()).unwrap();

    let review = accept(&request);
    assert_eq!(review.input_value(), COIN_VALUE);
    assert_eq!(review.fee(), unsigned.fee);
    // The wallet pays upstream's conventional fee, which is the warning boundary.
    assert!(!review.fee_above_standard());
    assert_eq!(unsigned.fee, 265_000);
    assert_eq!(review.expiry_height(), EXPIRY_HEIGHT);
    let [payment, change] = review.outputs() else {
        panic!("one payment and its change");
    };
    assert_eq!(payment.kind(), PqOutputKind::Transparent);
    assert!(payment.address().starts_with("tm"));
    assert_eq!(payment.value(), SEND_VALUE);
    assert!(!payment.is_claimed_change());
    assert_eq!(change.kind(), PqOutputKind::PqTransparent);
    assert!(change.address().starts_with("tutest1"));
    assert_eq!(change.value(), COIN_VALUE - SEND_VALUE - unsigned.fee);
    assert!(change.is_claimed_change());

    let response = sign(wallet.seed(), account(), &request, review.hash()).unwrap();
    let response = PqTransparentResponse::decode(&response.encode().unwrap()).unwrap();
    response.verify_binding(&request).unwrap();
    let transaction = complete(&unsigned, &response).unwrap();
    assert_eq!(transaction, wallet.sign_itself(&unsigned).unwrap());

    // The wallet side does verify: one changed signature bit is refused.
    let mut signature = response.signatures()[0].signature().to_vec();
    signature[100] ^= 1;
    assert!(unsigned.complete(&[(0, &signature)]).is_err());
    assert!(unsigned.complete(&[]).is_err());
}

#[test]
fn unclaimed_outputs_are_payments_shown_with_their_address() {
    let wallet = wallet();
    let pay = |to, origin| Output {
        to,
        value: None,
        origin,
    };
    let foreign = Receiver::PqTransparent(other_wallet().commitment(0).unwrap());
    // Our own key without an origin is a payment, not change.
    let unclaimed = Receiver::PqTransparent(wallet.commitment(0).unwrap());
    for (to, kind, prefix) in [
        (Receiver::P2sh, PqOutputKind::Transparent, "t2"),
        (foreign, PqOutputKind::PqTransparent, "tutest1"),
        (unclaimed, PqOutputKind::PqTransparent, "tutest1"),
    ] {
        let mut payment = wallet.payment().unwrap();
        payment.outputs = vec![pay(to, None)];
        let unsigned = wallet.build(&payment).unwrap();
        let request = export(&unsigned);
        let review = accept(&request);
        let [output] = review.outputs() else {
            panic!("one output");
        };
        assert_eq!(output.kind(), kind);
        assert!(output.address().starts_with(prefix), "{prefix}");
        assert!(!output.is_claimed_change());
        assert_eq!(output.value() + review.fee(), COIN_VALUE);
        let response = sign(wallet.seed(), account(), &request, review.hash()).unwrap();
        assert_eq!(
            complete(&unsigned, &response).unwrap(),
            wallet.sign_itself(&unsigned).unwrap()
        );
    }
}

#[test]
fn mainnet_is_refused_at_review_and_at_signing() {
    let wallet = wallet();
    let unsigned = wallet.build(&wallet.payment().unwrap()).unwrap();
    let testnet = account();
    let mainnet = PqAccount {
        network: NetworkId::Mainnet,
        ..testnet
    };
    let on = |network, unsigned: &Unsigned| {
        PqTransparentRequest::new(
            RequestId::new([9; 32]),
            network,
            COMMITMENT,
            &unsigned.pczt,
            &[&unsigned.funding[0]],
        )
        .unwrap()
    };
    let approved = accept(&export(&unsigned)).hash();
    for (account, request) in [
        (mainnet, on(NetworkId::Mainnet, &unsigned)),
        (mainnet, on(NetworkId::Testnet, &unsigned)),
        (testnet, on(NetworkId::Mainnet, &unsigned)),
    ] {
        assert_eq!(refusal_for(account, &request), PqError::WrongNetwork);
        // A genuine Testnet approval does not carry over.
        assert_eq!(
            sign(wallet.seed(), account, &request, approved).unwrap_err(),
            PqError::WrongNetwork
        );
    }
    // A Mainnet transaction in a Testnet envelope, then in a Mainnet one.
    let mut payment = wallet.payment().unwrap();
    payment.mainnet = true;
    let unsigned = wallet.build(&payment).unwrap();
    for (account, network) in [(testnet, NetworkId::Testnet), (mainnet, NetworkId::Mainnet)] {
        assert_eq!(
            refusal_for(account, &on(network, &unsigned)),
            PqError::WrongNetwork
        );
    }
}

#[test]
fn another_account_is_refused() {
    let unsigned = wallet().build(&wallet().payment().unwrap()).unwrap();
    let other = PqAccount {
        commitment: AccountCommitment::new([8; 32]),
        ..account()
    };
    assert_eq!(
        refusal_for(other, &export(&unsigned)),
        PqError::WrongAccount
    );
}

#[test]
fn missing_and_foreign_input_origins_are_refused() {
    let wallet = wallet();
    let ours = wallet.origin(0).unwrap();
    let cases = [
        (None, PqError::KeyOrigin),
        (Some(other_wallet().origin(0).unwrap()), PqError::KeyOrigin),
        (Some(with(ours, |o| o.account = 1)), PqError::KeyOrigin),
        // The high-volume mode, and the internal (change) scope this wallet never pays.
        (Some(with(ours, |o| o.mode = 1)), PqError::KeyOrigin),
        (Some(with(ours, |o| o.branch = 1)), PqError::KeyOrigin),
        // A ZIP 48 threshold key, and another ZIP's key.
        (
            Some(with(ours, |o| (o.zip_number, o.branch) = (48, 133_273))),
            PqError::KeyOrigin,
        ),
        (Some(with(ours, |o| o.zip_number = 334)), PqError::KeyOrigin),
        (
            Some(with(ours, |o| o.key_index = (1 << 31) - 1)),
            PqError::KeyOrigin,
        ),
    ];
    for (origin, expected) in cases {
        let mut payment = wallet.payment().unwrap();
        payment.inputs[0].origin = origin;
        assert_eq!(refusal(&payment), expected, "{origin:?}");
    }
    // Upstream's roles refuse an index of 2^31 and Mainnet's coin type in a Testnet
    // PCZT. Its parser keeps the first as it is and refuses the second.
    let mut payment = wallet.payment().unwrap();
    payment.inputs[0].origin = Some(with(ours, |o| o.key_index = 7));
    let unsigned = wallet.build(&payment).unwrap();
    let named = |coin_type, index| {
        let numbers = [varint(333), varint(coin_type), vec![0, 0], varint(index)];
        [ours.seed_fingerprint.to_vec(), numbers.concat()].concat()
    };
    for patched in [named(1, 1 << 31), named(133, 7)] {
        let pczt = replace_once(&unsigned.pczt, &named(1, 7), &patched);
        let request = request(&pczt, &unsigned.funding[0]);
        assert_eq!(refusal_for(account(), &request), PqError::KeyOrigin);
    }
    // Our coin under another of our keys.
    let mut payment = wallet.payment().unwrap();
    payment.inputs[0].origin = Some(with(ours, |o| o.key_index = 1));
    let request = export(&wallet.build(&payment).unwrap());
    assert_eq!(refusal_after_approval(&request), PqError::NotOwned);
    // Another seed's coin under our origin.
    let mut payment = other_wallet().payment().unwrap();
    payment.inputs[0].origin = Some(ours);
    payment.outputs.truncate(1);
    payment.outputs[0].value = None;
    let unsigned = other_wallet().build(&payment).unwrap();
    assert_eq!(
        refusal_after_approval(&export(&unsigned)),
        PqError::NotOwned
    );
}

fn with(mut origin: Origin, change: impl FnOnce(&mut Origin)) -> Origin {
    change(&mut origin);
    origin
}

#[test]
fn change_must_pay_a_key_of_ours_that_a_restore_would_find() {
    let wallet = wallet();
    let to_change = |key, origin| {
        let mut payment = wallet.payment().unwrap();
        payment.outputs[1].to = Receiver::PqTransparent(key);
        payment.outputs[1].origin = Some(origin);
        payment
    };
    let foreign = other_wallet();
    let theirs = foreign.origin(0).unwrap();
    // Pays someone else's key and gives our origin for it.
    let claimed = Origin {
        public_key: theirs.public_key,
        ..wallet.origin(0).unwrap()
    };
    let forged = to_change(foreign.commitment(0).unwrap(), claimed);
    let forged = export(&wallet.build(&forged).unwrap());
    // Shown with its address, as a claim.
    let shown = accept(&forged);
    assert!(shown.outputs()[1].is_claimed_change());
    assert!(shown.outputs()[1].address().starts_with("tutest1"));
    assert_eq!(refusal_after_approval(&forged), PqError::NotOwned);
    // Our origin for a key the output does not pay.
    let misnamed = to_change(foreign.commitment(0).unwrap(), wallet.origin(0).unwrap());
    assert_eq!(refusal(&misnamed), PqError::KeyOrigin);
    // Another seed's origin: ZIP 374 has a signer ignore it, so this is a payment.
    let theirs = to_change(foreign.commitment(0).unwrap(), theirs);
    let shown = accept(&export(&wallet.build(&theirs).unwrap()));
    assert!(!shown.outputs()[1].is_claimed_change());
    // Change goes no higher than a spent key, where a restored wallet finds it.
    for (index, accepted) in [(0, true), (1, true), (2, false), (10, false)] {
        let mut payment = to_change(
            wallet.commitment(index).unwrap(),
            wallet.origin(index).unwrap(),
        );
        payment.inputs = vec![wallet.input(1).unwrap()];
        let request = export(&wallet.build(&payment).unwrap());
        if accepted {
            assert!(accept(&request).outputs()[1].is_claimed_change(), "{index}");
        } else {
            assert_eq!(refusal_for(account(), &request), PqError::KeyOrigin);
        }
    }
}

/// `bytes` with every `from` replaced, and how many there were.
fn replaced(bytes: &[u8], from: &[u8; 32], to: &[u8; 32]) -> (Vec<u8>, usize) {
    let mut bytes = bytes.to_vec();
    let mut count = 0;
    for at in 0..bytes.len().saturating_sub(31) {
        if bytes[at..at + 32] == *from {
            bytes[at..at + 32].copy_from_slice(to);
            count += 1;
        }
    }
    (bytes, count)
}

/// Both commitments are computed here, because the test wallet uses the library
/// under test.
#[test]
fn our_key_is_paid_only_by_its_zip_273_commitment() {
    let wallet = wallet();
    // The script that spends the key: push it, then OP_CHECKPQSIG.
    let script = [&[40], &wallet.public_keys(0, 1).unwrap()[0][..], &[0xba]].concat();
    let current: [u8; 32] = blake2b_simd::Params::new()
        .hash_length(32)
        .personal(b"ZcashIP273Script")
        .hash(&script)
        .as_bytes()
        .try_into()
        .unwrap();
    let former: [u8; 32] = Sha256::digest(&script).into();
    let pay_change = |commitment| {
        let mut payment = wallet.payment().unwrap();
        payment.outputs[1].to = Receiver::PqTransparent(commitment);
        payment.outputs[1].origin = Some(wallet.origin(0).unwrap());
        wallet.build(&payment).unwrap()
    };

    // The coin and its change.
    let unsigned = pay_change(current);
    let (stale, commitments) = replaced(&unsigned.pczt, &current, &former);
    assert_eq!(commitments, 2);
    assert_eq!(replaced(&unsigned.funding[0], &current, &former).1, 1);
    let accepted = export(&unsigned);
    let approved = accept(&accepted).hash();
    sign(wallet.seed(), account(), &accepted, approved).unwrap();

    // Testnet coins made before zakura-core/common#862 commit with SHA-256, which the
    // origin's key does not produce.
    let change = export(&pay_change(former));
    assert_eq!(refusal_for(account(), &change), PqError::KeyOrigin);
    let coin = request(&stale, &unsigned.funding[0]);
    assert_eq!(refusal_for(account(), &coin), PqError::Malformed);
}

#[test]
fn unreviewed_bundles_and_inputs_are_refused() {
    let wallet = wallet();
    let mut ironwood = wallet.payment().unwrap();
    ironwood.outputs[0].to = Receiver::Ironwood;
    assert_eq!(refusal(&ironwood), PqError::Unsupported);

    let mut mixed = wallet.payment().unwrap();
    mixed.coins.push(wallet.coin(0, 0).unwrap());
    assert_eq!(refusal(&mixed), PqError::InputCount);

    let mut four = wallet.payment().unwrap();
    four.inputs = vec![wallet.input(0).unwrap(); 4];
    assert_eq!(refusal(&four), PqError::InputCount);

    let mut many = wallet.payment().unwrap();
    many.outputs = vec![
        Output {
            to: Receiver::P2pkh,
            value: Some(1_000),
            origin: None,
        };
        17
    ];
    many.outputs[16].value = None;
    assert_eq!(refusal(&many), PqError::ResourceLimit);
}

#[test]
fn null_and_duplicate_outpoints_are_refused() {
    let wallet = wallet();
    // The wallet library will not write either, so edit what it did write.
    let mut null = wallet.payment().unwrap();
    null.inputs[0].claimed_outpoint = Some(([0xa0; 32], 1));
    let unsigned = wallet.build(&null).unwrap();
    for index in [vec![1], varint(u32::MAX)] {
        let from = [&[0xa0; 32][..], &[1]].concat();
        let to = [vec![0; 32], index].concat();
        let pczt = replace_once(&unsigned.pczt, &from, &to);
        assert_eq!(
            refusal_for(account(), &request(&pczt, &unsigned.funding[0])),
            PqError::Outpoint
        );
    }

    // The second outpoint of a two-input request, made equal to the first.
    let mut two = wallet.payment().unwrap();
    two.inputs.push(wallet.input(1).unwrap());
    for (position, input) in two.inputs.iter_mut().enumerate() {
        input.claimed_outpoint = Some(([0xa0 + position as u8; 32], 1));
    }
    let unsigned = wallet.build(&two).unwrap();
    let pczt = replace_once(&unsigned.pczt, &[0xa1; 32], &[0xa0; 32]);
    assert_eq!(
        refusal_for(account(), &request(&pczt, &unsigned.funding[0])),
        PqError::Outpoint
    );
}

#[test]
fn the_spent_coin_must_be_in_the_funding_transaction() {
    let wallet = wallet();
    let payment = wallet.payment().unwrap();
    let unsigned = wallet.build(&payment).unwrap();

    let mut lie = payment.clone();
    lie.inputs[0].claimed_value = Some(COIN_VALUE + 1_000_000);
    assert_eq!(refusal(&lie), PqError::Funding);

    let mut elsewhere = payment.clone();
    elsewhere.inputs[0].claimed_outpoint = Some(([5; 32], 1));
    assert_eq!(refusal(&elsewhere), PqError::Funding);

    let mut spends_key_one = payment;
    spends_key_one.inputs = vec![wallet.input(1).unwrap()];
    let other = wallet.build(&spends_key_one).unwrap();
    assert_ne!(other.funding, unsigned.funding);
    let funded_by = |funding: &[u8]| refusal_for(account(), &request(&unsigned.pczt, funding));
    assert_eq!(funded_by(&other.funding[0]), PqError::Funding);

    let funding = &unsigned.funding[0];
    assert_eq!(funded_by(&[funding, &[0][..]].concat()), PqError::Malformed);
    assert_eq!(funded_by(&funding[..funding.len() - 1]), PqError::Malformed);
    for version in [4u8, 5, 6] {
        let mut older = funding.clone();
        older[0] = version;
        assert_eq!(funded_by(&older), PqError::Funding);
    }
    // A claimed length far beyond the bytes that follow.
    let huge = [&funding[..16], &[0xfe, 0xff, 0xff, 0xff, 0x01]].concat();
    assert_eq!(funded_by(&huge), PqError::Malformed);
}

#[test]
fn expiry_is_bounded() {
    let wallet = wallet();
    let unsigned = wallet.build(&wallet.payment().unwrap()).unwrap();
    let expiring = |height| {
        let pczt = replace_once(&unsigned.pczt, &varint(EXPIRY_HEIGHT), &varint(height));
        request(&pczt, &unsigned.funding[0])
    };
    for (height, expected) in [
        (0, PqError::ExpiryOutOfRange),
        (500_000_000, PqError::ExpiryOutOfRange),
        (u32::MAX, PqError::ExpiryOutOfRange),
        (1, PqError::ExpiresBeforeActivation),
        (TESTNET_NU8 - 1, PqError::ExpiresBeforeActivation),
    ] {
        assert_eq!(refusal_for(account(), &expiring(height)), expected);
    }
    for height in [TESTNET_NU8, 499_999_999] {
        assert_eq!(accept(&expiring(height)).expiry_height(), height);
    }
}

#[test]
fn unknown_fields_and_trailing_bytes_are_refused() {
    let wallet = wallet();
    let unsigned = wallet.build(&wallet.payment().unwrap()).unwrap();
    let of = |pczt: &[u8]| refusal_for(account(), &request(pczt, &unsigned.funding[0]));
    let end = unsigned.pczt.len();
    assert_eq!(of(&[&unsigned.pczt, &[0][..]].concat()), PqError::Malformed);
    // The last byte is the absent Ironwood bundle, none of which follows; before it is
    // the empty proprietary map of the last post-quantum output.
    for (at, expected) in [
        (end - 1, PqError::Malformed),
        (end - 2, PqError::Unsupported),
    ] {
        let mut pczt = unsigned.pczt.clone();
        assert_eq!(pczt[at], 0);
        pczt[at] = 1;
        assert_eq!(of(&pczt), expected);
    }
    // The same height in a longer encoding is not the same request.
    let mut padded = varint(EXPIRY_HEIGHT);
    *padded.last_mut().unwrap() |= 0x80;
    padded.push(0);
    let padded = replace_once(&unsigned.pczt, &varint(EXPIRY_HEIGHT), &padded);
    assert_eq!(of(&padded), PqError::Malformed);
}

#[test]
fn an_approval_signs_only_the_request_it_reviewed() {
    let wallet = wallet();
    let payment = wallet.payment().unwrap();
    let unsigned = wallet.build(&payment).unwrap();
    let approved = accept(&export(&unsigned)).hash();

    let mut more = payment.clone();
    more.outputs[0].value = Some(SEND_VALUE + 1);
    let mut elsewhere = payment;
    elsewhere.outputs[0].to = Receiver::P2sh;
    let mut others: Vec<_> = [more, elsewhere]
        .iter()
        .map(|payment| export(&wallet.build(payment).unwrap()))
        .collect();
    // The same transaction in another request.
    others.push(
        PqTransparentRequest::new(
            RequestId::new([10; 32]),
            NetworkId::Testnet,
            COMMITMENT,
            &unsigned.pczt,
            &[&unsigned.funding[0]],
        )
        .unwrap(),
    );
    // The same transaction without the claim that its change is ours.
    let mut unclaimed = wallet.payment().unwrap();
    unclaimed.outputs[1].origin = None;
    let unclaimed = export(&wallet.build(&unclaimed).unwrap());
    assert!(!accept(&unclaimed).outputs()[1].is_claimed_change());
    others.push(unclaimed);
    for request in &others {
        accept(request);
        assert_eq!(
            sign(wallet.seed(), account(), request, approved).unwrap_err(),
            PqError::ReviewChanged
        );
    }
    // Another seed refuses the approved request itself.
    assert_eq!(
        sign(
            other_wallet().seed(),
            account(),
            &export(&unsigned),
            approved
        )
        .unwrap_err(),
        PqError::KeyOrigin
    );
}

#[test]
fn no_mutated_request_matches_the_original_approval() {
    let wallet = wallet();
    let unsigned = wallet.build(&wallet.payment().unwrap()).unwrap();
    let original = accept(&export(&unsigned)).hash();
    for length in 1..unsigned.pczt.len() {
        let cut = request(&unsigned.pczt[..length], &unsigned.funding[0]);
        assert!(review(account(), &cut).is_err(), "{length}");
    }
    for at in 0..unsigned.pczt.len() {
        for bit in [0x01, 0x80] {
            let mut pczt = unsigned.pczt.clone();
            pczt[at] ^= bit;
            let changed = request(&pczt, &unsigned.funding[0]);
            if let Ok(review) = review(account(), &changed) {
                assert_ne!(review.hash(), original, "{at}");
            }
        }
    }
    for at in 0..unsigned.funding[0].len() {
        let mut funding = unsigned.funding[0].clone();
        funding[at] ^= 1;
        let changed = request(&unsigned.pczt, &funding);
        if let Ok(review) = review(account(), &changed) {
            assert_ne!(review.hash(), original, "{at}");
        }
    }
}

#[test]
fn what_review_cannot_show_is_refused_in_a_wallet_built_request() {
    let wallet = wallet();
    let unsigned = wallet.build(&wallet.payment().unwrap()).unwrap();
    let pczt = &unsigned.pczt;
    let refused = |pczt: Vec<u8>| refusal_for(account(), &request(&pczt, &unsigned.funding[0]));
    let fee = varint(u32::try_from(unsigned.fee).unwrap());
    // The global from the expiry on: the fee, then the burn, Testnet's coin type, the
    // modifiable flags, no proprietary field, and the transparent bundle.
    let global = |burn: u8, flags: u8| {
        [
            varint(EXPIRY_HEIGHT),
            fee.clone(),
            vec![burn, 1, flags, 0, 1],
        ]
        .concat()
    };
    for (burn, flags) in [(1, 0), (0, 1), (0, 2), (0, 0x80)] {
        let changed = replace_once(pczt, &global(0, 0), &global(burn, flags));
        assert_eq!(refused(changed), PqError::Unsupported, "{burn} {flags}");
    }
    // A lock time, in place of none or of zero.
    let unlocked = [&[0][..], &global(0, 0)].concat();
    let unlocked = if pczt.windows(unlocked.len()).any(|w| w == unlocked) {
        unlocked
    } else {
        [&[1, 0][..], &global(0, 0)].concat()
    };
    let locked = [&[1, 5][..], &global(0, 0)].concat();
    assert_eq!(
        refused(replace_once(pczt, &unlocked, &locked)),
        PqError::Unsupported
    );
    // The change output's origin ends the bundle. After it come its user address and
    // proprietary field, then the Sapling, Orchard and Ironwood options.
    let ours = wallet.origin(0).unwrap();
    let origin = [
        &ours.seed_fingerprint[..],
        &varint(333),
        &[1, 0, 0, 0, 1, 0],
    ]
    .concat();
    let end = [&origin[..], &[0; 5]].concat();
    let addressed = [&origin[..], &[1, 3], b"abc", &[0; 4]].concat();
    assert_eq!(
        refused(replace_once(pczt, &end, &addressed)),
        PqError::Unsupported
    );
    for others in [[1, 0, 0], [0, 1, 0]] {
        let bundled = [&pczt[..pczt.len() - 3], &others[..]].concat();
        assert_eq!(refused(bundled), PqError::Unsupported, "{others:?}");
    }
    // The format before ZIP 374.
    let v4 = [&b"PCZT\x04\0\0\0"[..], &pczt[8..]].concat();
    assert_eq!(refused(v4), PqError::Unsupported);
}
