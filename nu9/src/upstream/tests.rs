mod host;
mod hybrid;
use super::*;
use crate::Network;
use host::{Options, build};
use orchard::{
    circuit::{KeySwitchAuthKey, KeySwitchAuthProof},
    hardware_wallet::{BONSAI_V2, payment_message},
};

fn account() -> Account {
    Account::derive(Network::Regtest, 0, &[7; 32]).unwrap()
}

#[test]
fn device_proof_round_trip() {
    let account = account();
    let host = build(&account, Options::default());
    let bytes = host.bytes();
    let review = account.review(&bytes, 999).unwrap();
    let shown = review.summary().clone();
    assert_eq!(shown.fee, 120_000);
    assert_eq!(shown.fee, shown.rule_min_fee);
    assert_eq!(shown.switched_value, 380_000);
    assert_eq!(shown.sighash, host.digest);
    let approved = review.approve(&shown).unwrap();
    let proof = account.authorize(approved).unwrap();
    println!(
        "request={} proof={} prove_ns={} synthesize_and_prove_ns={}",
        bytes.len(),
        proof.bytes.len(),
        proof.proving_time.as_nanos(),
        proof.synthesis_and_proving_time.as_nanos()
    );
    let verifier = KeySwitchAuthKey::new().unwrap();
    let proof = KeySwitchAuthProof::from_bytes(proof.bytes);
    assert!(verifier.verify(&host.commitment, &host.digest, &proof));
    let mut wrong = host.digest;
    wrong[0] ^= 1;
    assert!(!verifier.verify(&host.commitment, &wrong, &proof));
}

#[test]
fn bonsai_lite_shielded_signature() {
    let a = account();
    let host = build(&a, Options::default());
    let review = a.review(&host.bytes(), 999).unwrap();
    let shown = review.summary().clone();
    let signature = a
        .sign_bonsai_probe(&review.approve(&shown).unwrap())
        .unwrap();
    let msg = payment_message(&host.digest, &(0..10));
    assert!(bonsai::verify(
        a.public_key(),
        &msg,
        BONSAI_V2.context,
        &signature
    ));
}

#[test]
fn mainnet_is_blocked_before_deriving_any_keys() {
    assert!(matches!(
        Account::derive(Network::Mainnet, 0, &[7; 32]),
        Err(Error::MainnetBlockedPendingAudit)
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
            ..Default::default()
        },
    );
    let r = a.review(&host.bytes(), 999).unwrap();
    let s = r.summary();
    assert_eq!((s.joinsplits, s.orchard_spends), (2, 1));
    assert_eq!(s.input_value, 1_500_000);
    assert_eq!(s.switched_value, 1_380_000);
    assert_eq!(s.rule_min_fee, 260_000);
    assert_eq!(s.sighash, host.digest);
}

#[test]
fn fee_over_rule_minimum() {
    let a = account();
    let host = build(
        &a,
        Options {
            overpay: true,
            ..Default::default()
        },
    );
    assert_eq!(
        a.review(&host.bytes(), 999).unwrap_err(),
        Error::FeeExceedsMinimum
    );
}

#[test]
fn external_recipient_can_only_receive_zero() {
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
    let mut bad = bytes;
    bad.push(0);
    assert_eq!(a.review(&bad, 999).unwrap_err(), Error::InvalidWire);
}

#[test]
fn only_live_nu9_transactions() {
    let a = account();
    let mut host = build(&a, Options::default());
    for expiry in [0, 999, 500_000_000] {
        host.header.expiry_height = expiry;
        assert_eq!(
            a.review(&host.bytes(), 999).unwrap_err(),
            Error::InvalidExpiry
        );
    }
    host.header.expiry_height = 1000;
    host.header.consensus_branch_id = zcash_protocol::consensus::BranchId::Nu8.into();
    assert_eq!(
        a.review(&host.bytes(), 999).unwrap_err(),
        Error::InvalidShape
    );
}

#[test]
fn only_key_switch_bundles_and_proof_budget() {
    use zcash_primitives::transaction::v7::{BundleData, BundleId};
    let a = account();
    let mut host = build(&a, Options::default());
    for count in [0, 3, 255] {
        host.notes[0] = count;
        assert_eq!(
            a.review(&host.bytes(), 999).unwrap_err(),
            Error::InvalidShape
        );
    }
    host.notes[0] = 1;
    host.effects.insert(
        0,
        BundleData {
            bundle: BundleId::TRANSPARENT,
            data: vec![],
        },
    );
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
    host.effects[0].data[0] = 2;
    assert_eq!(
        a.review(&host.bytes(), 999).unwrap_err(),
        Error::InvalidShape
    );
}

const NOTE: usize = 43 + 8 + 32 + 32;
const OUTPUT: usize = 43 + 8 + 32 + 4 + 1 + 4;
const SEALED: usize = 32 + 32 + 580 + 80;
const FIRST_OUTPUT: usize = 1 + 2 + 320 + 8;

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
        Error::InvalidInput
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
        .copy_within(at..at + NOTE, at + 2 + 10 * NOTE + 2 * OUTPUT);
    let nf = 3 + 9 * 32;
    host.effects[0]
        .data
        .copy_within(nf..nf + 32, nf + 2 + 320 + 8 + 2 * SEALED);
    assert_eq!(
        a.review(&host.bytes(), 999).unwrap_err(),
        Error::DuplicateNullifier
    );
}

#[test]
fn input_nullifiers_and_commitment_are_recomputed() {
    let a = account();
    let mut host = build(&a, Options::default());
    host.effects[0].data[3] ^= 1;
    assert_eq!(
        a.review(&host.bytes(), 999).unwrap_err(),
        Error::NullifierMismatch
    );
    host.effects[0].data[3] ^= 1;
    host.effects[0].data[FIRST_OUTPUT + 2 * SEALED + 1] ^= 1;
    assert_eq!(
        a.review(&host.bytes(), 999).unwrap_err(),
        Error::CommitmentMismatch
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
    for (i, offset) in [(0, 321), (1, 323)] {
        host.effects[i].data[offset] ^= 1;
        assert_eq!(
            a.review(&host.bytes(), 999).unwrap_err(),
            Error::BalanceMismatch
        );
        host.effects[i].data[offset] ^= 1;
    }
    for i in 0..3 {
        let v = host.balances[i].value;
        host.balances[i].value = (v.get() + 1).try_into().unwrap();
        assert_eq!(
            a.review(&host.bytes(), 999).unwrap_err(),
            Error::BalanceMismatch
        );
        host.balances[i].value = v;
    }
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
    assert_eq!(
        a.review(&host.bytes(), 999).unwrap_err(),
        Error::HybridNotSupported
    );
}

#[test]
fn corrupt_encryption_including_padding() {
    let a = account();
    let mut host = build(&a, Options::default());
    // Hybrid delivery preserves cmx and epk but changes the encrypted note
    // and outgoing ciphertext. HWKS has no separate mode byte.
    for start in [FIRST_OUTPUT, FIRST_OUTPUT + SEALED] {
        for offsets in [&[64, 644][..], &[64], &[644]] {
            for offset in offsets {
                host.effects[0].data[start + offset] ^= 1;
            }
            assert_eq!(
                a.review(&host.bytes(), 999).unwrap_err(),
                Error::HybridNotSupported
            );
            for offset in offsets {
                host.effects[0].data[start + offset] ^= 1;
            }
        }
        host.effects[0].data[start] ^= 1;
        assert_eq!(
            a.review(&host.bytes(), 999).unwrap_err(),
            Error::OutputMismatch
        );
        host.effects[0].data[start] ^= 1;
    }
}

#[test]
fn a_changed_payload_hash_cannot_reuse_confirmation() {
    let a = account();
    let mut host = build(&a, Options::default());
    let shown = a.review(&host.bytes(), 999).unwrap().summary().clone();
    *host.effects[0].data.last_mut().unwrap() ^= 1;
    let changed = a.review(&host.bytes(), 999).unwrap();
    assert_ne!(changed.summary().sighash, host.digest);
    assert!(matches!(changed.approve(&shown), Err(Error::ReviewChanged)));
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
fn changed_anchor_requires_confirmation_even_with_identical_sighash() {
    let a = account();
    let mut host = build(&a, Options::default());
    let shown = a.review(&host.bytes(), 999).unwrap().summary().clone();
    host.auth[0].data[0] ^= 1;
    let changed = a.review(&host.bytes(), 999).unwrap();
    assert_eq!(changed.summary().sighash, shown.sighash);
    assert!(matches!(changed.approve(&shown), Err(Error::ReviewChanged)));
}
