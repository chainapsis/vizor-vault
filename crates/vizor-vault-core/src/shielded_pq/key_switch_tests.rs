use super::{
    Account, KeySwitchError as Error, KeySwitchMode, MAX_REQUEST_BYTES, Network,
    test_host::{NOTE, OUTPUT, Options, account, build, request, ua},
};
use orchard::circuit::{KeySwitchAuthKey, KeySwitchAuthProof};

#[test]
fn device_proof_round_trip() {
    let account = account();
    let host = build(&account, Options::default());
    let bytes = host.bytes();
    assert!(bytes.starts_with(b"HWKS\x10\x01"));
    let review = account.review(&bytes, 999).unwrap();
    let shown = review.summary().clone();
    assert!(shown.self_upgrade_only);
    assert_eq!(shown.mode(), KeySwitchMode::SelfUpgrade);
    assert!(shown.external_outputs.is_empty());
    assert_eq!(shown.total_leaving_zat, shown.fee);
    assert_eq!(shown.fee, 120_000);
    assert_eq!(shown.fee, shown.rule_min_fee);
    assert_eq!(shown.moved_to_new_keys_zat, 380_000);
    assert_eq!(shown.sighash, host.digest);
    let approved = review.approve(&shown).unwrap();
    let proof = account.authorize(approved).unwrap();

    let verifier = KeySwitchAuthKey::new().unwrap();
    let truncated = KeySwitchAuthProof::from_bytes(proof.bytes[..proof.bytes.len() - 1].to_vec());
    assert!(!verifier.verify(&host.commitment, &host.digest, &truncated));
    let proof = KeySwitchAuthProof::from_bytes(proof.bytes);
    assert!(verifier.verify(&host.commitment, &host.digest, &proof));
    let mut wrong = host.digest;
    wrong[0] ^= 1;
    assert!(!verifier.verify(&host.commitment, &wrong, &proof));
}

#[test]
fn mainnet_key_switch_matches_the_host_and_signs_in_the_mainnet_domain() {
    let account = Account::derive(Network::Mainnet, 0, &[7; 32]).unwrap();
    let host = build(
        &account,
        Options {
            payment: true,
            ..Default::default()
        },
    );
    let review = account.review(&host.bytes(), 999).unwrap();
    let shown = review.summary().clone();
    assert_eq!(shown.network, Network::Mainnet);
    assert_eq!(shown.sighash, host.digest);
    assert!(shown.external_outputs[0].address.starts_with("u1"));
    let proof = account.authorize(review.approve(&shown).unwrap()).unwrap();
    assert!(KeySwitchAuthKey::new().unwrap().verify(
        &host.commitment,
        &host.digest,
        &KeySwitchAuthProof::from_bytes(proof.bytes)
    ));
}

#[test]
fn two_splits_and_an_orchard_spend_match_the_full_transaction() {
    let a = Account::derive(Network::Testnet, 4, &[8; 32]).unwrap();
    let host = build(
        &a,
        Options {
            extra_split: true,
            old: true,
            fee: Some(120_000),
            ..Default::default()
        },
    );
    let r = a.review(&host.bytes(), 999).unwrap();
    let s = r.summary();
    assert_eq!((s.joinsplits, s.orchard_spends), (2, 1));
    assert_eq!(s.input_value, 1_500_000);
    assert_eq!(s.orchard_released_zat, 500_000);
    let mut changed = s.clone();
    changed.orchard_released_zat = 0;
    assert!(matches!(
        a.review(&host.bytes(), 999).unwrap().approve(&changed),
        Err(Error::ReviewChanged)
    ));
    assert_eq!(s.moved_to_new_keys_zat, 1_380_000);
    assert_eq!(s.fee, 120_000);
    assert_eq!(s.rule_min_fee, 260_000);
    assert_eq!(s.sighash, host.digest);
}

#[test]
fn key_switch_refuses_offsetting_public_joinsplit_balances() {
    let a = account();
    let host = build(
        &a,
        Options {
            extra_split: true,
            ..Default::default()
        },
    );
    let mut facts = super::rebuild::facts(&a, &host.bytes(), 999).unwrap();
    facts.splits[0].outputs[0].value -= 1;
    facts.splits[1].outputs[0].value += 1;
    assert_eq!(
        super::key_switch::review(facts).unwrap_err(),
        Error::BalanceMismatch
    );
}

#[test]
fn key_switch_requires_a_positive_fee_but_allows_rule_deviations() {
    let a = account();
    for payment in [false, true] {
        for fee in [0, 119_999, 120_000, 120_001] {
            let host = build(
                &a,
                Options {
                    payment,
                    fee: Some(fee),
                    ..Default::default()
                },
            );
            let result = a.review(&host.bytes(), 999);
            if fee == 0 {
                assert_eq!(result.unwrap_err(), Error::ZeroFee);
            } else {
                let review = result.unwrap();
                let shown = review.summary().clone();
                assert_eq!(shown.fee, fee as u64);
                assert_eq!(shown.rule_min_fee, 120_000);
                assert_eq!(
                    shown.total_leaving_zat,
                    shown.fee + if payment { 90_000 } else { 0 }
                );
                review.approve(&shown).unwrap();
            }
        }
    }
}

#[test]
fn unlabelled_external_recipient_can_only_receive_zero() {
    let a = account();
    let host = build(
        &a,
        Options {
            external: true,
            ..Default::default()
        },
    );
    assert_eq!(
        a.review(&host.bytes(), 999).unwrap_err(),
        Error::ExternalRecipient
    );
}

#[test]
fn no_memo_even_on_padding() {
    let a = account();
    for i in 0..2 {
        let host = build(
            &a,
            Options {
                memo: Some(i),
                ..Default::default()
            },
        );
        assert_eq!(
            a.review(&host.bytes(), 999).unwrap_err(),
            Error::NonEmptyMemo
        );
    }
}

#[test]
fn rejects_oversize_truncated_wrong_kind_and_trailing_bytes() {
    let a = account();
    assert_eq!(
        a.review(&vec![0; MAX_REQUEST_BYTES + 1], 999).unwrap_err(),
        Error::TooLarge
    );
    let bytes = build(&a, Options::default()).bytes();
    for n in [0, 5, 9, 10, bytes.len() - 1] {
        assert!(a.review(&bytes[..n], 999).is_err());
    }
    for offset in [4, 5, 10] {
        let mut bad = bytes.clone();
        bad[offset] ^= 1;
        assert!(a.review(&bad, 999).is_err());
    }
    let mut v15 = bytes.clone();
    v15[4] = 0x0f;
    assert_eq!(a.review(&v15, 999).unwrap_err(), Error::InvalidWire);
    let mut bad = bytes;
    bad.push(0);
    assert_eq!(a.review(&bad, 999).unwrap_err(), Error::InvalidWire);
}

#[test]
fn only_live_nu9_transactions() {
    let a = account();
    let mut host = build(&a, Options::default());
    for (expiry, expected) in [
        (0, Error::ExpiryOutOfRange),
        (998, Error::ConsensusBranchExpiry),
        (999, Error::ConsensusBranchExpiry),
        (500_000_000, Error::ExpiryOutOfRange),
    ] {
        host.header.expiry_height = expiry;
        assert_eq!(a.review(&host.bytes(), 999).unwrap_err(), expected);
    }
    host.header.expiry_height = 1000;
    host.header.consensus_branch_id = zcash_protocol::consensus::BranchId::Nu8.into();
    assert_eq!(
        a.review(&host.bytes(), 999).unwrap_err(),
        Error::UnsupportedConsensusBranch
    );
}

#[test]
fn only_key_switch_bundles_and_proof_budget() {
    let a = account();
    let mut host = build(&a, Options::default());
    for (count, expected) in [
        (0, Error::InvalidShape),
        (3, Error::TooLarge),
        (255, Error::TooLarge),
    ] {
        host.notes[0] = count;
        assert_eq!(a.review(&host.bytes(), 999).unwrap_err(), expected);
    }
    host.notes[0] = 1;
    host.notes[1] = 5;
    assert_eq!(
        a.review(&host.bytes(), 999).unwrap_err(),
        Error::InvalidShape
    );
    let mut host = build(
        &a,
        Options {
            old: true,
            extra_split: true,
            ..Default::default()
        },
    );
    let count = host.notes.len() - 10 * NOTE - 1;
    host.notes[count] = 2;
    assert_eq!(a.review(&host.bytes(), 999).unwrap_err(), Error::TooLarge);
}

const FIRST_OUTPUT: usize = 1 + 2 + 10 * NOTE;

#[test]
fn legacy_ownership_includes_padding() {
    let a = account();
    let mut host = build(&a, Options::default());
    let address = a
        .switched
        .address_at(0u32, zip32::Scope::External)
        .to_raw_address_bytes();
    let padding = 3 + NOTE;
    host.notes[padding..padding + 43].copy_from_slice(&address);
    assert_eq!(
        a.review(&host.bytes(), 999).unwrap_err(),
        Error::WrongAccount
    );
}

#[test]
fn duplicate_nullifier_across_otherwise_valid_splits() {
    let a = account();
    let mut host = build(
        &a,
        Options {
            extra_split: true,
            ..Default::default()
        },
    );
    // Repeat a padding note whose nullifier does not seed either output.
    let at = 3 + 9 * NOTE;
    host.notes
        .copy_within(at..at + NOTE, at + 2 + 10 * NOTE + 2 * OUTPUT + 43);
    assert_eq!(
        a.review(&host.bytes(), 999).unwrap_err(),
        Error::DuplicateNullifier
    );
}

#[test]
fn key_switch_requires_the_paired_wallet_digest() {
    let a = account();
    let mut host = build(&a, Options::default());
    let missing = request(1, host.header, host.fee, None, &host.notes);
    assert_eq!(a.review(&missing, 999).unwrap_err(), Error::InvalidWire);
    host.digest[0] ^= 1;
    assert_eq!(
        a.review(&host.bytes(), 999).unwrap_err(),
        Error::SighashMismatch
    );
}

#[test]
fn check_each_balance_and_the_fee_delta() {
    let a = account();
    let mut host = build(
        &a,
        Options {
            old: true,
            ..Default::default()
        },
    );
    for offset in [3 + 43, FIRST_OUTPUT, host.notes.len() - 10 * NOTE + 43] {
        host.notes[offset] ^= 1;
        assert_eq!(
            a.review(&host.bytes(), 999).unwrap_err(),
            Error::BalanceMismatch
        );
        host.notes[offset] ^= 1;
    }
    host.fee += 1;
    assert_eq!(
        a.review(&host.bytes(), 999).unwrap_err(),
        Error::BalanceMismatch
    );
}

#[test]
fn hybrid_delivery_is_unsupported() {
    let a = account();
    let host = build(
        &a,
        Options {
            hybrid: true,
            ..Default::default()
        },
    );
    // Without a hybrid receiver tag, different encryption is detectable only by its digest.
    assert_eq!(
        a.review(&host.bytes(), 999).unwrap_err(),
        Error::SighashMismatch
    );
}

#[test]
fn output_seeds_and_hashes_including_padding_are_bound() {
    let a = account();
    let mut host = build(&a, Options::default());
    for start in [FIRST_OUTPUT, FIRST_OUTPUT + OUTPUT] {
        for offset in [8, 40] {
            host.notes[start + offset] ^= 1;
            assert_eq!(
                a.review(&host.bytes(), 999).unwrap_err(),
                Error::SighashMismatch
            );
            host.notes[start + offset] ^= 1;
        }
    }
}

#[test]
fn exact_amount_is_only_allowed_for_an_external_payment() {
    let a = account();
    let host = build(
        &a,
        Options {
            payment: true,
            missing_change: true,
            ..Default::default()
        },
    );
    let review = a.review(&host.bytes(), 999).unwrap();
    let shown = review.summary();
    assert_eq!(shown.mode(), KeySwitchMode::PayAndUpgrade);
    assert_eq!(shown.moved_to_new_keys_zat, 0);
    assert_eq!(shown.external_outputs[0].amount_zat, 380_000);
    assert_eq!(shown.total_leaving_zat, shown.input_value);
    assert_eq!(shown.sighash, host.digest);
    let empty = build(
        &a,
        Options {
            fee: Some(500_000),
            ..Default::default()
        },
    );
    assert_eq!(
        a.review(&empty.bytes(), 999).unwrap_err(),
        Error::MissingChange
    );
}

#[test]
fn wrong_account_cannot_prove_an_approved_statement() {
    let a = account();
    let host = build(&a, Options::default());
    let review = a.review(&host.bytes(), 999).unwrap();
    let shown = review.summary().clone();
    let other = Account::derive(Network::Regtest, 0, &[8; 32]).unwrap();
    assert!(matches!(
        other.authorize(review.approve(&shown).unwrap()),
        Err(Error::ReviewChanged)
    ));
}

#[test]
fn different_address_text_requires_confirmation_even_with_identical_sighash() {
    use zcash_address::unified::{Address, Container, Encoding, Receiver, Revision, Uitem};
    use zcash_protocol::consensus::NetworkType;
    let a = account();
    let mut host = build(
        &a,
        Options {
            payment: true,
            ..Default::default()
        },
    );
    let original = a.review(&host.bytes(), 999).unwrap();
    let shown = original.summary().clone();
    let text = &shown.external_outputs[0].address;
    let receiver = Address::decode(text).unwrap().2.items().remove(0);
    let other = Address::try_from_items(
        Revision::R0,
        vec![Uitem::Data(receiver), Uitem::Data(Receiver::P2pkh([1; 20]))],
    )
    .unwrap()
    .encode(&NetworkType::Regtest);
    let start = FIRST_OUTPUT + OUTPUT;
    let mut encoded = vec![];
    super::test_host::prefix(&mut encoded, other.as_bytes());
    host.notes.splice(start..start + 4 + text.len(), encoded);
    let changed = a.review(&host.bytes(), 999).unwrap();
    assert_eq!(changed.summary().sighash, shown.sighash);
    assert_ne!(
        original.review_hash().unwrap(),
        changed.review_hash().unwrap()
    );
    assert!(matches!(changed.approve(&shown), Err(Error::ReviewChanged)));
}

#[test]
fn pay_and_upgrade_proves_and_cannot_be_displayed_as_self_upgrade() {
    let a = account();
    let host = build(
        &a,
        Options {
            payment: true,
            memo: Some(1),
            extra_split: true,
            old: true,
            ..Default::default()
        },
    );
    let bytes = host.bytes();
    let review = || a.review(&bytes, 999).unwrap();
    let shown = review().summary().clone();
    assert_eq!(shown.mode(), KeySwitchMode::PayAndUpgrade);
    assert!(!shown.self_upgrade_only);
    assert_eq!(shown.sighash, host.digest);
    assert_eq!(shown.total_leaving_zat, 180_001 + 260_000);
    assert_eq!(shown.moved_to_new_keys_zat, 1_059_999);
    assert_eq!(shown.external_outputs.len(), 2);
    let first = orchard::keys::FullViewingKey::from(
        &orchard::keys::SpendingKey::from_bytes([19; 32]).unwrap(),
    )
    .address_at(0u32, zip32::Scope::External);
    for (i, expected) in [first, a.legacy.address_at(5u32, zip32::Scope::External)]
        .into_iter()
        .enumerate()
    {
        let output = &shown.external_outputs[i];
        assert_eq!(output.address, ua(a.network, expected));
        assert_eq!(output.amount_zat, 90_000 + i as u64);
        assert_eq!(output.memo.as_deref(), Some("hidden"));
    }
    let mut disguised = shown.clone();
    disguised.self_upgrade_only = true;
    disguised.external_outputs.clear();
    disguised.total_leaving_zat = shown.fee;
    assert!(matches!(
        review().approve(&disguised),
        Err(Error::ReviewChanged)
    ));
    let proof = a.authorize(review().approve(&shown).unwrap()).unwrap();
    assert!(KeySwitchAuthKey::new().unwrap().verify(
        &host.commitment,
        &host.digest,
        &KeySwitchAuthProof::from_bytes(proof.bytes)
    ));
}

#[test]
fn pay_and_upgrade_checks_address_change_and_memo() {
    let a = account();
    for (mut options, expected) in [
        (
            Options {
                wrong_address: true,
                ..Default::default()
            },
            Error::SighashMismatch,
        ),
        (
            Options {
                oversized_address: true,
                ..Default::default()
            },
            Error::HybridNotSupported,
        ),
        (
            Options {
                memo: Some(0),
                ..Default::default()
            },
            Error::NonEmptyMemo,
        ),
    ] {
        options.payment = true;
        assert_eq!(
            a.review(&build(&a, options).bytes(), 999).unwrap_err(),
            expected
        );
    }
    let mut host = build(
        &a,
        Options {
            payment: true,
            ..Default::default()
        },
    );
    let review = a.review(&host.bytes(), 999).unwrap();
    assert!(review.summary().external_outputs[0].memo.is_none());
    host.notes[FIRST_OUTPUT + 40] ^= 1;
    assert_eq!(
        a.review(&host.bytes(), 999).unwrap_err(),
        Error::SighashMismatch
    );
}
