//! Synthetic counterpart of the wallet's private HWKS payment encoder.
//! Keep the full payloads for Common's independent Effects::sighash.
use super::{
    Account, KeySwitchError as Error, MAX_REQUEST_BYTES, Network, ReviewedRequest,
    account_tests::fixture,
    test_host::{NOTE, OUTPUT, account, build, inputs, output, request, ua},
};
use orchard::{
    NoteVersion,
    hardware_wallet::{BONSAI_V2, JoinSplitNotes, payment_message},
    keys::{FullViewingKey, SpendingKey},
    value::NoteValue,
};
use vizor_vault_test_host::hwks_fixture::{
    hybrid_output, ironwood_opaque_payload_hash, random_output,
};
use zcash_primitives::transaction::v7::{
    Header,
    ironwood_joinsplit::{Effects, EncryptedJoinSplit, JoinSplit, JoinSplitKind},
};
use zcash_protocol::{
    consensus::BranchId,
    memo::MemoBytes,
    value::{ZatBalance, Zatoshis},
};
use zip32::Scope;

#[derive(Default)]
struct Options {
    fee: Option<i64>,
    expiry: Option<u32>,
    hybrid: bool,
    foreign_change: bool,
    change_memo: bool,
    extra_recipients: u8,
    duplicate: bool,
    wrong_recipient: bool,
    oversized_address: bool,
}

struct Host {
    header: Header,
    fee: i64,
    notes: Vec<u8>,
    recipient: String,
    digest: [u8; 32],
}

impl Host {
    fn bytes(&self) -> Vec<u8> {
        request(3, self.header, self.fee, Some(self.digest), &self.notes)
    }

    fn build(a: &Account, fives: u8, two: bool, options: Options) -> Self {
        let count = fives + u8::from(two);
        let mut host = Self {
            header: Header {
                consensus_branch_id: BranchId::Nu9.into(),
                expiry_height: options.expiry.unwrap_or(1000),
            },
            fee: 0,
            notes: vec![count],
            recipient: String::new(),
            digest: [0; 32],
        };
        let mut encrypted = vec![];
        for j in 0..fives {
            encrypted.push(host.add::<5>(a, j, &options));
        }
        if two {
            encrypted.push(host.add::<2>(a, fives, &options));
        }
        let effects = Effects::new(
            host.header,
            Zatoshis::from_nonnegative_i64(host.fee).unwrap(),
            JoinSplitKind::Payment,
            encrypted,
        );
        if options.duplicate {
            use zcash_primitives::transaction::v7::ironwood_joinsplit::Error as CommonError;
            assert!(matches!(effects, Err(CommonError::DuplicateNullifier)));
        } else {
            host.digest = effects.unwrap().sighash();
        }
        host
    }

    fn add<const N: usize>(&mut self, a: &Account, j: u8, opt: &Options) -> EncryptedJoinSplit {
        self.notes.extend([N as u8; 2]);
        let salt = if opt.duplicate { 1 } else { 1 + j * 5 };
        let spent = inputs::<N>(&mut self.notes, &a.switched, NoteVersion::V3, salt);
        let other = FullViewingKey::from(&SpendingKey::from_bytes([19; 32]).unwrap());
        let to = other.address_at(0u32, Scope::External);
        self.recipient = ua(a.network, to);
        let change = if opt.foreign_change {
            to
        } else {
            a.switched.address_at(0u32, Scope::Internal)
        };
        let fee = opt.fee.unwrap_or(if N == 2 { 64_000 } else { 80_000 });
        self.fee += fee;
        let change_value = if j == 0 { 100_000 } else { 0 };
        let change_index = 1 + usize::from(opt.extra_recipients);
        let outputs = std::array::from_fn::<_, N, _>(|i| {
            let (addr, value) = match i {
                0 => (
                    to,
                    500_000 - fee as u64 - change_value - u64::from(opt.extra_recipients) * 10_000,
                ),
                i if i < change_index => (other.address_at(i as u32, Scope::External), 10_000),
                i if i == change_index && change_value > 0 => (change, change_value),
                _ => (other.address_at(2u32, Scope::External), 0),
            };
            (addr, NoteValue::from_raw(value), [30 + j * 5 + i as u8; 32])
        });
        let js = JoinSplitNotes::new(&a.switched, spent, outputs).unwrap();
        let mut sealed = vec![];
        let mut payloads = vec![];
        for (i, note) in js.outputs().iter().enumerate() {
            let memo = match (j, i) {
                (0, 0) => MemoBytes::from_bytes(b"invoice 7").unwrap(),
                (_, i) if i == change_index && opt.change_memo => {
                    MemoBytes::from_bytes(b"hidden").unwrap()
                }
                _ => MemoBytes::empty(),
            };
            let address = if i >= change_index {
                String::new()
            } else if opt.oversized_address {
                "x".repeat(2621)
            } else if opt.wrong_recipient {
                ua(a.network, other.address_at(1u32, Scope::External))
            } else {
                ua(a.network, note.recipient())
            };
            let ovk = a.switched.to_ovk(if i == change_index && change_value > 0 {
                Scope::Internal
            } else {
                Scope::External
            });
            let (ciphertext, payload) = if opt.hybrid && i == 0 {
                hybrid_output(*note, *memo.as_array(), &ovk)
            } else {
                random_output(*note, *memo.as_array(), &ovk)
            };
            output(
                &mut self.notes,
                note,
                ironwood_opaque_payload_hash(payload.as_bytes()),
                &memo,
                (i < change_index).then_some(address.as_str()),
                note.value().inner() == 0 || opt.foreign_change,
            );
            sealed.push(ciphertext);
            payloads.push(payload);
        }
        EncryptedJoinSplit::new(
            JoinSplit {
                nullifiers: js.nullifiers().to_vec(),
                value_balance: ZatBalance::from_i64(js.value_balance()).unwrap(),
                outputs: sealed,
            },
            payloads,
        )
        .unwrap()
    }
}

#[test]
fn payment_review_commits_the_rule_minimum_as_field_six() {
    let a = account();
    let host = Host::build(&a, 0, true, Options::default());
    let review = a.review_pq_shielded(&host.bytes(), 999).unwrap();
    let hash = review.review_hash().unwrap();
    let bytes = ReviewedRequest::PqShielded(review)
        .canonical_review_bytes()
        .unwrap();
    // Field 6, varint 64,000.
    assert!(bytes.ends_with(&[0x30, 0x80, 0xf4, 0x03]));
    use sha2::{Digest, Sha256};
    let expected: [u8; 32] = Sha256::new()
        .chain_update(vizor_vault_protocol::hash_domains::PQ_SHIELDED_REVIEW)
        .chain_update(&*bytes)
        .finalize()
        .into();
    assert_eq!(hash.as_bytes(), &expected);
}

#[test]
fn payment_binds_small_split_amounts_and_rejects_offsetting_public_balances() {
    use super::facts::{Output, PaymentFacts, Split};
    let facts = |first, second| PaymentFacts {
        network: Network::Testnet,
        account: 0,
        public: [0; 36],
        expiry: 1000,
        splits: [(5000, first), (10000, second)]
            .into_iter()
            .map(|(input, value)| Split {
                inputs: vec![(input, [0; 32])],
                outputs: vec![Output {
                    value,
                    recipient: Some("recipient".into()),
                    hybrid: false,
                    is_padding: false,
                    memo: None,
                }],
            })
            .collect(),
        fee: 5000,
        rule_min_fee: 5000,
        request_id: [0; 32],
        sighash: [0; 32],
    };
    let a = super::pq_shielded::review(facts(1, 9999)).unwrap();
    let b = super::pq_shielded::review(facts(5000, 5000)).unwrap();
    assert_eq!(a.summary().split_amounts_zat, [1, 9999]);
    assert_ne!(a.review_hash().unwrap(), b.review_hash().unwrap());
    assert_eq!(
        super::pq_shielded::review(facts(5001, 4999)).unwrap_err(),
        Error::BalanceMismatch
    );
}

#[test]
fn payment_requires_a_positive_fee_but_allows_rule_deviations() {
    let a = account();
    for fee in [0, 63_999, 64_000, 64_001] {
        let host = Host::build(
            &a,
            0,
            true,
            Options {
                fee: Some(fee),
                ..Default::default()
            },
        );
        let result = a.review_pq_shielded(&host.bytes(), 999);
        if fee == 0 {
            assert_eq!(result.unwrap_err(), Error::ZeroFee);
        } else {
            let review = result.unwrap();
            let shown = review.summary().clone();
            assert_eq!(shown.total_inputs, 2);
            assert_eq!(review.funded_notes(), 1);
            assert_eq!(shown.fee, fee as u64);
            assert_eq!(shown.rule_min_fee, 64_000);
            assert_eq!(shown.total_leaving_zat, shown.amount + shown.fee);
            review.approve(&shown, 0..shown.total_inputs).unwrap();
        }
    }
}

#[test]
fn payment_does_not_release_a_signature_that_fails_self_verification() {
    let a = account();
    let host = Host::build(&a, 0, true, Options::default());
    let review = a.review_pq_shielded(&host.bytes(), 999).unwrap();
    let shown = review.summary().clone();
    let approved = review.approve(&shown, 0..shown.total_inputs).unwrap();
    // Match the approved public identity but sign with different test material
    // so that only the final signature verification can reject this result.
    let mut inconsistent = Account::derive(Network::Regtest, 0, &[3; 32]).unwrap();
    inconsistent.public.clone_from(&a.public);
    assert!(matches!(
        inconsistent.sign_pq_shielded(approved),
        Err(Error::SigningFailed)
    ));
}

#[test]
fn payment_signature_round_trip() {
    check_payment_signature(account());
}

#[test]
fn mainnet_payment_signature_round_trip() {
    check_payment_signature(Account::derive(Network::Mainnet, 0, &[7; 32]).unwrap());
}

fn check_payment_signature(a: Account) {
    let host = Host::build(&a, 1, true, Options::default());
    let bytes = host.bytes();
    let review = a.review_pq_shielded(&bytes, 999).unwrap();
    assert_eq!(
        review.review_hash().unwrap(),
        a.review_pq_shielded(&bytes, 999)
            .unwrap()
            .review_hash()
            .unwrap()
    );
    let summary = review.summary().clone();
    assert_eq!(summary.network, a.network);
    assert_eq!(summary.total_leaving_zat, 900_000);
    assert_eq!(summary.sighash, host.digest);
    assert_eq!(summary.recipient, host.recipient);
    assert_eq!(summary.memo.as_deref(), Some("invoice 7"));
    assert_eq!((summary.joinsplits, summary.total_inputs), (2, 7));
    assert_eq!(summary.split_amounts_zat, [320_000, 436_000]);
    assert_eq!(review.funded_notes(), 2);
    assert_eq!(
        (
            summary.input_value,
            summary.amount,
            summary.change,
            summary.fee
        ),
        (1_000_000, 756_000, 100_000, 144_000)
    );
    let signed = a
        .sign_pq_shielded(review.approve(&summary, 0..7).unwrap())
        .unwrap();
    assert_eq!(signed.as_bytes().len(), 8954);

    let verify = |digest, range| {
        bonsai_lite::verify(
            a.public_key(),
            &payment_message(&digest, &range),
            BONSAI_V2.context,
            signed.as_bytes(),
        )
    };
    assert!(verify(host.digest, 0..7));
    assert!(!verify([0; 32], 0..7));
    assert!(!verify(host.digest, 0..5));
    assert!(!verify(host.digest, 1..7));
}

#[test]
fn every_supported_shape_matches_common() {
    let a = account();
    for (five, two) in [(0, true), (1, false), (2, false), (2, true), (3, false)] {
        let host = Host::build(&a, five, two, Options::default());
        let review = a.review_pq_shielded(&host.bytes(), 999).unwrap();
        assert_eq!(review.summary().sighash, host.digest);
        assert_eq!(
            review.summary().total_inputs,
            u16::from(five * 5 + u8::from(two) * 2)
        );
    }
}

#[test]
fn approval_requires_full_range_account_and_displayed_digest() {
    let a = account();
    let mut host = Host::build(&a, 1, true, Options::default());
    let bytes = host.bytes();
    let review = || a.review_pq_shielded(&bytes, 999).unwrap();
    let shown = review().summary().clone();
    for range in [0..0, 0..5, 5..7, 1..7, 0..8] {
        assert!(matches!(
            review().approve(&shown, range),
            Err(Error::InvalidInputRange)
        ));
    }
    let other = Account::derive(Network::Regtest, 0, &[3; 32]).unwrap();
    assert!(matches!(
        other.sign_pq_shielded(review().approve(&shown, 0..7).unwrap()),
        Err(Error::ReviewChanged)
    ));
    // Only hashes are on the wire. A changed hash must invalidate prior
    // confirmation and cannot produce a signature for the host transaction.
    let hash = host.notes.len() - OUTPUT + 40;
    host.notes[hash] ^= 1;
    assert_eq!(
        a.review_pq_shielded(&host.bytes(), 999).unwrap_err(),
        Error::SighashMismatch
    );
    let changed = a
        .review_pq_shielded(
            &Host::build(
                &a,
                1,
                true,
                Options {
                    fee: Some(79_999),
                    ..Default::default()
                },
            )
            .bytes(),
            999,
        )
        .unwrap();
    assert_ne!(changed.summary().sighash, shown.sighash);
    assert!(matches!(
        changed.approve(&shown, 0..7),
        Err(Error::ReviewChanged)
    ));
}

#[test]
fn checks_late_inputs_and_padding_across_splits() {
    let a = account();
    let duplicate = Host::build(
        &a,
        1,
        true,
        Options {
            duplicate: true,
            ..Default::default()
        },
    );
    assert_eq!(
        a.review_pq_shielded(&duplicate.bytes(), 999).unwrap_err(),
        Error::DuplicateNullifier
    );
    let mut host = Host::build(&a, 1, true, Options::default());
    let last = host.notes.len() - 2 * OUTPUT - 4 - host.recipient.len() - 43 - NOTE;
    host.notes[last + NOTE - 1] ^= 1;
    assert_eq!(
        a.review_pq_shielded(&host.bytes(), 999).unwrap_err(),
        Error::SighashMismatch
    );
    host.notes[last + NOTE - 1] ^= 1;
    let legacy = a
        .legacy
        .address_at(0u32, Scope::External)
        .to_raw_address_bytes();
    host.notes[last..last + 43].copy_from_slice(&legacy);
    assert_eq!(
        a.review_pq_shielded(&host.bytes(), 999).unwrap_err(),
        Error::WrongAccount
    );
}

#[test]
fn rejects_inconsistent_recipient_change_memo_and_hybrid_delivery() {
    let a = account();
    for (opt, expected) in [
        (
            Options {
                wrong_recipient: true,
                ..Default::default()
            },
            Error::SighashMismatch,
        ),
        (
            Options {
                foreign_change: true,
                ..Default::default()
            },
            Error::ExternalRecipient,
        ),
        (
            Options {
                change_memo: true,
                ..Default::default()
            },
            Error::InvalidMemo,
        ),
        (
            Options {
                hybrid: true,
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
    ] {
        let host = Host::build(&a, 0, true, opt);
        assert_eq!(
            a.review_pq_shielded(&host.bytes(), 999).unwrap_err(),
            expected
        );
    }
}

#[test]
fn checks_last_padding_and_fee_and_requires_a_digest() {
    let a = account();
    let mut host = Host::build(&a, 1, true, Options::default());
    let last = host.notes.len() - 43 - OUTPUT;
    for (offset, expected) in [
        (last, Error::ExternalRecipient),
        (last + 8, Error::SighashMismatch),
        (last + 40, Error::SighashMismatch),
        (last + 76, Error::NonEmptyMemo),
        (last + 77, Error::HybridNotSupported),
    ] {
        host.notes[offset] ^= 1;
        assert_eq!(
            a.review_pq_shielded(&host.bytes(), 999).unwrap_err(),
            expected
        );
        host.notes[offset] ^= 1;
    }
    host.notes[last + 77] = 0xff;
    assert_eq!(
        a.review_pq_shielded(&host.bytes(), 999).unwrap_err(),
        Error::InvalidWire
    );
    host.notes[last + 77] = 2;
    let missing = request(3, host.header, host.fee, None, &host.notes);
    assert_eq!(
        a.review_pq_shielded(&missing, 999).unwrap_err(),
        Error::InvalidWire
    );
    host.digest[0] ^= 1;
    assert_eq!(
        a.review_pq_shielded(&host.bytes(), 999).unwrap_err(),
        Error::SighashMismatch
    );
    host.fee -= 1;
    assert_eq!(
        a.review_pq_shielded(&host.bytes(), 999).unwrap_err(),
        Error::BalanceMismatch
    );
}

#[test]
fn v16_payment_requires_both_empty_coin_lists_and_rejects_v15() {
    let a = account();
    let host = Host::build(&a, 0, true, Options::default());
    let mut bytes = host.bytes();
    assert!(bytes.starts_with(b"HWKS\x10\x03"));
    assert!(bytes.ends_with(&[0, 0]));
    let review = a.review_pq_shielded(&bytes, 999).unwrap();
    assert_eq!(review.summary().recipient, host.recipient);
    assert_eq!(review.summary().sighash, host.digest);
    for _ in 0..2 {
        bytes.pop();
        assert_eq!(
            a.review_pq_shielded(&bytes, 999).unwrap_err(),
            Error::InvalidWire
        );
    }
    bytes[4] = 0x0f;
    assert_eq!(
        a.review_pq_shielded(&bytes, 999).unwrap_err(),
        Error::InvalidWire
    );
}

#[test]
fn rejects_two_to_four_shielded_recipients_even_with_a_matching_digest() {
    let a = account();
    for recipients in 2..=4 {
        let host = Host::build(
            &a,
            1,
            false,
            Options {
                extra_recipients: recipients - 1,
                ..Default::default()
            },
        );
        assert_eq!(
            a.review_pq_shielded(&host.bytes(), 999).unwrap_err(),
            Error::ExternalRecipient
        );
    }
}

#[test]
fn rejects_transparent_and_pq_transparent_coins() {
    use zcash_address::{ToAddress, ZcashAddress, unified::PqScheme};
    use zcash_keys::address::UnifiedAddress;

    let a = account();
    let net = a.network.network_type();
    let host = Host::build(&a, 0, true, Options::default());
    let bytes = host.bytes();
    let without_coins = &bytes[..bytes.len() - 2];
    for receiver in [
        ZcashAddress::from_transparent_p2pkh(net, [5; 20]),
        ZcashAddress::from_transparent_p2sh(net, [5; 20]),
        UnifiedAddress::from_pq_transparent_receiver(PqScheme::Bonsai, [6; 32], None, None)
            .to_zcash_address(net),
    ] {
        let mut payment = without_coins.to_vec();
        payment.extend([0, 1]);
        payment.extend(60_000u64.to_le_bytes());
        payment.push(1);
        super::test_host::prefix(&mut payment, receiver.encode().as_bytes());
        assert_eq!(
            a.review_pq_shielded(&payment, 999).unwrap_err(),
            Error::UnsupportedCoins
        );
    }
    for chain in [0, 1, 2] {
        let mut payment = without_coins.to_vec();
        payment.push(1);
        payment.extend([7; 32]);
        payment.extend(0u32.to_le_bytes());
        payment.extend(60_000u64.to_le_bytes());
        payment.push(chain);
        payment.extend(0u32.to_le_bytes());
        payment.push(0);
        assert_eq!(
            a.review_pq_shielded(&payment, 999).unwrap_err(),
            Error::UnsupportedCoins
        );
    }
}

#[test]
fn rejects_hybrid_tags_on_regtest() {
    let a = account();
    let host = Host::build(&a, 0, true, Options::default());
    let end = host.notes.len();
    let address_end = end - OUTPUT;
    let address_tag = address_end - host.recipient.len() - 4 - 1;
    for (offset, key_at, tag) in [(address_tag, address_end, 3), (end - 1, end, 4)] {
        let mut notes = host.notes.clone();
        notes[offset] = tag;
        notes.splice(key_at..key_at, [7; 32]);
        let bytes = request(3, host.header, host.fee, Some(host.digest), &notes);
        assert_eq!(
            a.review_pq_shielded(&bytes, 999).unwrap_err(),
            Error::HybridNotSupported
        );
    }
}

#[test]
fn bounded_v7_payment_only() {
    let a = account();
    let mut host = Host::build(&a, 0, true, Options::default());
    let bad = |bytes: &[u8]| a.review_pq_shielded(bytes, 999).unwrap_err();
    assert_eq!(bad(&vec![0; MAX_REQUEST_BYTES + 1]), Error::TooLarge);
    let bytes = host.bytes();
    assert_eq!(bad(b"ZIWP"), Error::InvalidWire);
    assert_eq!(bad(&bytes[..bytes.len() - 1]), Error::InvalidWire);
    for offset in [4, 5, 22] {
        let mut damaged = bytes.clone();
        damaged[offset] ^= 1;
        assert_eq!(bad(&damaged), Error::InvalidWire);
    }
    let mut trailing = bytes;
    trailing.push(0);
    assert_eq!(bad(&trailing), Error::InvalidWire);
    for (count, expected) in [
        (0, Error::InvalidShape),
        (2, Error::InvalidShape),
        (4, Error::TooLarge),
        (255, Error::TooLarge),
    ] {
        host.notes[0] = count;
        assert_eq!(bad(&host.bytes()), expected);
    }
    host.notes[0] = 1;
    for (expiry, expected) in [
        (0, Error::ExpiryOutOfRange),
        (998, Error::ConsensusBranchExpiry),
        (999, Error::ConsensusBranchExpiry),
        (500_000_000, Error::ExpiryOutOfRange),
    ] {
        host.header.expiry_height = expiry;
        assert_eq!(bad(&host.bytes()), expected);
    }
    host.header.expiry_height = 1000;
    host.header.consensus_branch_id = BranchId::Nu8.into();
    assert_eq!(bad(&host.bytes()), Error::UnsupportedConsensusBranch);
}

#[test]
fn typed_testnet_round_binds_the_account_operation_and_actual_authorization() {
    use vizor_vault_protocol::{
        NetworkId, RequestFormat, RequestId, SigningRequest,
        logical_manifest::LogicalOperationId,
        signing_round::{
            SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse,
            SigningRoundResponseItem,
        },
    };
    let network = NetworkId::Testnet;
    let seed = &[0x51; 64];
    let export = fixture(network, "address", seed);
    let ctx = crate::AccountContext::from_account_export(&export).unwrap();
    let a = Account::derive(Network::Testnet, 0, seed).unwrap();
    let other = Account::derive(Network::Testnet, 0, &[0x72; 64]).unwrap();
    // Regtest shares Testnet's coin type, but cannot approve a Testnet round.
    let regtest = Account::derive(Network::Regtest, 0, seed).unwrap();
    for (format, body) in [
        (
            RequestFormat::HwksKeySwitch,
            build(&a, Default::default()).bytes(),
        ),
        (
            RequestFormat::HwksPqShielded,
            Host::build(&a, 0, true, Options::default()).bytes(),
        ),
    ] {
        let build = |op| {
            let member = SigningRequest::with_format(
                RequestId::new([4; 32]),
                network,
                ctx.account_commitment(),
                format,
                body.clone(),
            )
            .unwrap();
            SigningRoundRequest::new(
                LogicalOperationId::new([op; 32]),
                network,
                ctx.account_commitment(),
                vec![SigningRoundRequestChild::new(0, member)],
            )
            .unwrap()
        };
        let request = build(1);
        assert!(matches!(
            other.review_request(&ctx, &request, 999),
            Err(Error::InvalidKey)
        ));
        assert!(matches!(
            regtest.review_request(&ctx, &request, 999),
            Err(Error::NetworkMismatch)
        ));
        let (review, binding) = a.review_request(&ctx, &request, 999).unwrap();
        assert_ne!(binding, a.review_request(&ctx, &build(2), 999).unwrap().1);
        let item = match review {
            ReviewedRequest::KeySwitch(r) => {
                let shown = r.summary().clone();
                let proof = a.authorize(r.approve(&shown).unwrap()).unwrap();
                SigningRoundResponseItem::key_switch(proof.bytes).unwrap()
            }
            ReviewedRequest::PqShielded(r) => {
                let shown = r.summary().clone();
                let signature = a
                    .sign_pq_shielded(r.approve(&shown, 0..shown.total_inputs).unwrap())
                    .unwrap();
                SigningRoundResponseItem::pq_shielded(signature.as_bytes().to_vec()).unwrap()
            }
        };
        let response = SigningRoundResponse::new(&request, binding, vec![item]).unwrap();
        let wire = response.encode_sensitive().unwrap();
        let decoded = SigningRoundResponse::decode_for_request(&wire, &request, false).unwrap();
        decoded.verify_binding(&request, binding).unwrap();
        assert_eq!(decoded, response);
        assert!(SigningRoundResponse::decode_for_request(&wire, &build(2), false).is_err());
    }
}

#[test]
fn public_testnet_hwks_vectors() {
    use super::test_host::Options as Switch;
    let wallet = vizor_vault_test_host::pq_wallet::PqWallet::public("").unwrap();
    let account = Account::derive(Network::Testnet, 0, wallet.seed()).unwrap();
    let expiry = Some(5_000_000);
    for (name, options) in [
        ("self", Switch::default()),
        (
            "pay",
            Switch {
                payment: true,
                ..Default::default()
            },
        ),
        (
            "max",
            Switch {
                payment: true,
                missing_change: true,
                ..Default::default()
            },
        ),
        (
            "fee",
            Switch {
                fee: Some(120_001),
                ..Default::default()
            },
        ),
        (
            "underpay",
            Switch {
                payment: true,
                fee: Some(119_999),
                ..Default::default()
            },
        ),
        (
            "hybrid",
            Switch {
                payment: true,
                hybrid_address: true,
                hybrid: true,
                ..Default::default()
            },
        ),
    ] {
        check_vector(name, build(&account, Switch { expiry, ..options }).bytes());
    }
    check_vector(
        "payment",
        Host::build(
            &account,
            0,
            true,
            Options {
                expiry,
                ..Default::default()
            },
        )
        .bytes(),
    );
}

pub(super) fn check_vector(name: &str, bytes: Vec<u8>) {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../vizor-vault-store/tests/hwks")
        .join(format!("{name}.hwks"));
    if std::env::var_os("VAULT_WRITE_HWKS_FIXTURES").is_some() {
        std::fs::write(&path, &bytes).unwrap();
    }
    assert_eq!(std::fs::read(path).unwrap(), bytes, "{name}");
}

#[test]
fn public_mainnet_hwks_vectors() {
    use super::test_host::Options as Switch;
    let wallet = vizor_vault_test_host::pq_wallet::PqWallet::public("").unwrap();
    let account = Account::derive(Network::Mainnet, 0, wallet.seed()).unwrap();
    let expiry = Some(5_000_000);
    check_vector(
        "mainnet-pay",
        build(
            &account,
            Switch {
                payment: true,
                expiry,
                ..Default::default()
            },
        )
        .bytes(),
    );
    check_vector(
        "mainnet-payment",
        Host::build(
            &account,
            0,
            true,
            Options {
                expiry,
                ..Default::default()
            },
        )
        .bytes(),
    );
}
