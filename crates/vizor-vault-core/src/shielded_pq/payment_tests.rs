//! Synthetic counterpart of the wallet's private HWKS payment encoder.
//! Keep the full payloads for Common's independent Effects::sighash.
use super::{
    Account, KeySwitchError as Error, MAX_REQUEST_BYTES, Network, ReviewedRequest,
    account_tests::fixture,
    test_host::{NOTE, OUTPUT, SEALED, account, build, inputs, prefix, ua},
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
use zcash_address::unified::{self, Encoding};
use zcash_primitives::transaction::v7::{
    BundleData, BundleId, Envelope, Header, ValuePoolDelta,
    ironwood_joinsplit::{Effects, EncryptedJoinSplit, JoinSplit, JoinSplitKind},
};
use zcash_protocol::{
    consensus::{BranchId, NetworkType},
    memo::MemoBytes,
    value::{ZatBalance, Zatoshis},
};
use zip32::Scope;

#[derive(Default)]
struct Options {
    fee: Option<i64>,
    hybrid: bool,
    foreign_change: bool,
    hidden_memo: bool,
    duplicate: bool,
    wrong_recipient: bool,
    oversized_address: bool,
}

struct Host {
    header: Header,
    fee: i64,
    iron: Vec<u8>,
    notes: Vec<u8>,
    recipient: String,
    digest: [u8; 32],
}

impl Host {
    fn bytes(&self) -> Vec<u8> {
        let bundle = BundleId::IRONWOOD_JOINSPLIT;
        let envelope = Envelope::new(
            self.header,
            if self.fee == 0 {
                vec![]
            } else {
                vec![
                    ValuePoolDelta {
                        bundle,
                        value: self.fee.try_into().unwrap(),
                    },
                    ValuePoolDelta {
                        bundle: BundleId::FEE,
                        value: (-self.fee).try_into().unwrap(),
                    },
                ]
            },
            vec![BundleData {
                bundle,
                data: self.iron.clone(),
            }],
            vec![BundleData {
                bundle,
                data: vec![3; 32],
            }],
        )
        .unwrap();
        let mut tx = vec![];
        envelope.write(&mut tx).unwrap();
        let mut bytes = b"HWKS\x0e\x05".to_vec();
        prefix(&mut bytes, &tx);
        bytes.extend(&self.notes);
        bytes
    }

    fn build(a: &Account, fives: u8, two: bool, options: Options) -> Self {
        let count = fives + u8::from(two);
        let mut host = Self {
            header: Header {
                consensus_branch_id: BranchId::Nu9.into(),
                expiry_height: 1000,
            },
            fee: 0,
            iron: vec![count],
            notes: vec![count],
            recipient: String::new(),
            digest: [0; 32],
        };
        let mut encrypted = vec![];
        let mut hashes = vec![];
        for j in 0..fives {
            encrypted.push(host.add::<5>(a, j, &options, &mut hashes));
        }
        if two {
            encrypted.push(host.add::<2>(a, fives, &options, &mut hashes));
        }
        host.iron.push(1);
        host.iron.extend(hashes);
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

    fn add<const N: usize>(
        &mut self,
        a: &Account,
        j: u8,
        opt: &Options,
        hashes: &mut Vec<u8>,
    ) -> EncryptedJoinSplit {
        self.notes.extend([N as u8; 2]);
        let salt = if opt.duplicate { 1 } else { 1 + j * 5 };
        let spent = inputs::<N>(&mut self.notes, &a.switched, NoteVersion::V3, salt);
        let other = FullViewingKey::from(&SpendingKey::from_bytes([19; 32]).unwrap());
        let to = other.address_at(0u32, Scope::External);
        self.recipient = ua(to);
        if a.network == Network::Testnet {
            self.recipient = unified::Address::decode(&self.recipient)
                .unwrap()
                .2
                .encode(&NetworkType::Test);
        }
        let change = if opt.foreign_change {
            to
        } else {
            a.switched.address_at(0u32, Scope::Internal)
        };
        let fee = opt.fee.unwrap_or(if N == 2 { 64_000 } else { 80_000 });
        self.fee += fee;
        let change_value = if j == 0 { 100_000 } else { 0 };
        let outputs = std::array::from_fn::<_, N, _>(|i| {
            let (addr, value) = match i {
                0 => (to, 500_000 - fee as u64 - change_value),
                1 if change_value > 0 => (change, change_value),
                _ => (other.address_at(2u32, Scope::External), 0),
            };
            (addr, NoteValue::from_raw(value), [30 + j * 5 + i as u8; 32])
        });
        let js = JoinSplitNotes::new(&a.switched, spent, outputs).unwrap();
        self.iron.extend([N as u8; 2]);
        self.iron
            .extend(js.nullifiers().into_iter().flat_map(|nf| nf.to_bytes()));
        self.iron.extend(js.value_balance().to_le_bytes());
        let mut sealed = vec![];
        let mut payloads = vec![];
        for (i, note) in js.outputs().iter().enumerate() {
            let memo = match (j, i) {
                (0, 0) => MemoBytes::from_bytes(b"invoice 7").unwrap(),
                (_, 1) if opt.hidden_memo => MemoBytes::from_bytes(b"hidden").unwrap(),
                _ => MemoBytes::empty(),
            };
            self.notes.extend(note.recipient().to_raw_address_bytes());
            self.notes.extend(note.value().inner().to_le_bytes());
            self.notes.extend(note.rseed().as_bytes());
            prefix(&mut self.notes, memo.as_slice());
            let address = if i != 0 {
                String::new()
            } else if opt.oversized_address {
                "x".repeat(2621)
            } else if opt.wrong_recipient {
                ua(other.address_at(1u32, Scope::External))
            } else {
                self.recipient.clone()
            };
            prefix(&mut self.notes, address.as_bytes());
            let ovk = a.switched.to_ovk(if i == 1 && change_value > 0 {
                Scope::Internal
            } else {
                Scope::External
            });
            let (output, payload) = if opt.hybrid && i == 0 {
                hybrid_output(*note, memo.into_bytes(), &ovk)
            } else {
                random_output(*note, memo.into_bytes(), &ovk)
            };
            self.iron.extend(output.cmx().to_bytes());
            self.iron.extend(output.ephemeral_key().0);
            self.iron.extend(output.enc_ciphertext());
            self.iron.extend(output.out_ciphertext());
            hashes.extend(ironwood_opaque_payload_hash(payload.as_bytes()));
            sealed.push(output);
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
    let a = account();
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
    assert_eq!(summary.total_leaving_zat, 900_000);
    assert_eq!(summary.sighash, host.digest);
    assert_eq!(summary.recipient, host.recipient);
    assert_eq!(summary.memo.as_deref(), Some("invoice 7"));
    assert_eq!((summary.joinsplits, summary.total_inputs), (2, 7));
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
    *host.iron.last_mut().unwrap() ^= 1;
    let changed = a.review_pq_shielded(&host.bytes(), 999).unwrap();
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
    let nf = 3 + 5 * 32 + 8 + 5 * SEALED + 2 + 32;
    host.iron[nf] ^= 1;
    assert_eq!(
        a.review_pq_shielded(&host.bytes(), 999).unwrap_err(),
        Error::NullifierMismatch
    );
    host.iron[nf] ^= 1;
    let legacy = a
        .legacy
        .address_at(0u32, Scope::External)
        .to_raw_address_bytes();
    let last = host.notes.len() - 2 * OUTPUT - host.recipient.len() - NOTE;
    host.notes[last..last + 43].copy_from_slice(&legacy);
    assert_eq!(
        a.review_pq_shielded(&host.bytes(), 999).unwrap_err(),
        Error::InvalidInput
    );
}

#[test]
fn rejects_inconsistent_recipient_memo_change_and_hybrid_delivery() {
    let a = account();
    for (opt, expected) in [
        (
            Options {
                wrong_recipient: true,
                ..Default::default()
            },
            Error::OutputMismatch,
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
                hidden_memo: true,
                ..Default::default()
            },
            Error::InvalidMemo,
        ),
        (
            Options {
                hybrid: true,
                ..Default::default()
            },
            Error::HybridNotSupported,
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
fn checks_both_ciphertexts_and_balances_of_last_split() {
    let a = account();
    let mut host = Host::build(&a, 1, true, Options::default());
    let last = host.iron.len() - 7 * 32 - 1 - SEALED;
    for (offset, expected) in [
        (last, Error::OutputMismatch),
        (last + 64, Error::HybridNotSupported),
        (last + 64 + 580, Error::HybridNotSupported),
        (last - SEALED - 8, Error::BalanceMismatch),
    ] {
        host.iron[offset] ^= 1;
        assert_eq!(
            a.review_pq_shielded(&host.bytes(), 999).unwrap_err(),
            expected
        );
        host.iron[offset] ^= 1;
    }
    host.fee -= 1;
    assert_eq!(
        a.review_pq_shielded(&host.bytes(), 999).unwrap_err(),
        Error::BalanceMismatch
    );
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
    for offset in [4, 5, 10, 14] {
        let mut damaged = bytes.clone();
        damaged[offset] ^= 1;
        assert_eq!(bad(&damaged), Error::InvalidWire);
    }
    let mut trailing = bytes;
    trailing.push(0);
    assert_eq!(bad(&trailing), Error::InvalidWire);
    for count in [0, 2, 4, 255] {
        host.notes[0] = count;
        assert_eq!(bad(&host.bytes()), Error::InvalidShape);
    }
    host.notes[0] = 1;
    for expiry in [0, 999, 500_000_000] {
        host.header.expiry_height = expiry;
        assert_eq!(bad(&host.bytes()), Error::InvalidExpiry);
    }
    host.header.expiry_height = 1000;
    host.header.consensus_branch_id = BranchId::Nu8.into();
    assert_eq!(bad(&host.bytes()), Error::InvalidShape);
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
