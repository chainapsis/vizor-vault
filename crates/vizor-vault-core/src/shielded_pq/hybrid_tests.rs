//! Build the host side with upstream delivery and Effects, independently of Vault's rebuild.
use super::{
    Account, KeySwitchError as Error, Network,
    test_host::{NOTE, inputs, notes, prefix, request, ua},
};
use orchard::{
    NoteVersion, hardware_wallet::JoinSplitNotes, keys::FullViewingKey, value::NoteValue,
};
use vizor_vault_test_host::{
    hwks_fixture::{ironwood_opaque_payload_hash, random_output},
    pq_wallet::PqWallet,
};
use zcash_keys::hybrid::{HybridViewingKey, PQHybridIronwood};
use zcash_primitives::transaction::v7::{
    Header,
    ironwood_joinsplit::{Effects, EncryptedJoinSplit, JoinSplit, JoinSplitKind},
};
use zcash_protocol::{
    consensus::{BranchId, NetworkType},
    memo::MemoBytes,
    value::{ZatBalance, Zatoshis},
};
use zip32::Scope;

fn account(network: Network) -> Account {
    Account::derive(network, 0, PqWallet::public("").unwrap().seed()).unwrap()
}

#[test]
fn kind_three_accepts_only_scannable_own_receivers() {
    let a = account(Network::Testnet);
    let viewing = HybridViewingKey::new(a.switched.clone());
    for (scope, index, accepted) in [
        (Scope::External, 0u64, true),
        (Scope::External, 255, true),
        (Scope::External, 256, false),
        (Scope::External, 1000, false),
        (Scope::External, u64::from(u32::MAX) + 1, false),
        (Scope::Internal, 0, false),
    ] {
        let receiver = viewing.receiver_at(index, scope);
        let mut bytes = vec![1; 8 + 32 + 32];
        bytes[..8].copy_from_slice(&1u64.to_le_bytes());
        prefix(&mut bytes, MemoBytes::empty().as_slice());
        bytes.push(3);
        prefix(&mut bytes, receiver.encode(NetworkType::Test).as_bytes());
        bytes.extend([1; 32]);
        let result = super::wire::Reader(&bytes).output(&a, true);
        if accepted {
            assert_eq!(result.unwrap().parts.0, *receiver.ironwood());
        } else {
            assert_eq!(result.err(), Some(Error::HybridNotSupported));
        }
    }
}

fn payment<const N: usize>(a: &Account, firmware: bool) -> Vec<u8> {
    payment_with_kinds::<N>(a, firmware, [3, 4])
}

fn payment_with_kinds<const N: usize>(a: &Account, firmware: bool, kinds: [u8; 2]) -> Vec<u8> {
    let header = Header {
        consensus_branch_id: BranchId::Nu9.into(),
        expiry_height: if firmware { 1000 } else { 5_000_000 },
    };
    let fee = if firmware {
        10_000
    } else if N == 2 {
        64_000
    } else {
        80_000
    };
    let other = FullViewingKey::from(&orchard::keys::SpendingKey::from_bytes([19; 32]).unwrap());
    let recipient = if firmware {
        let theirs = Account::derive(Network::Mainnet, 0, &[9; 32]).unwrap();
        let mut raw = theirs
            .legacy
            .address_at(0u32, Scope::External)
            .to_raw_address_bytes()
            .to_vec();
        raw.resize(zcash_address::unified::hybrid::RECEIVER_LEN, 0);
        PQHybridIronwood::from_bytes(raw.as_slice().try_into().unwrap()).unwrap()
    } else {
        HybridViewingKey::new(other.clone()).receiver_at(0u32, Scope::External)
    };
    let change = HybridViewingKey::new(a.switched.clone()).receiver_at(0u32, Scope::Internal);
    let mut wire = vec![1, N as u8, N as u8];
    let spent = if firmware {
        let mut values = [0; N];
        values[..2].copy_from_slice(&[70_000, 40_000]);
        notes(&mut wire, &a.switched, NoteVersion::V3, 1, values)
    } else {
        inputs::<N>(&mut wire, &a.switched, NoteVersion::V3, 1)
    };
    let outputs = std::array::from_fn::<_, N, _>(|i| {
        let (addr, value) = match i {
            0 => (*recipient.ironwood(), 400_000 - fee),
            1 => (*change.ironwood(), 100_000),
            _ => (other.address_at(2u32, Scope::External), 0),
        };
        if firmware {
            (addr, NoteValue::from_raw(50_000), [3 + i as u8; 32])
        } else {
            (addr, NoteValue::from_raw(value), [30 + i as u8; 32])
        }
    });
    let js = JoinSplitNotes::new(&a.switched, spent, outputs).unwrap();
    let ovk = a.switched.to_ovk(Scope::External);
    let mut sealed = vec![];
    let mut payloads = vec![];
    let mut rng = vizor_vault_test_host::hwks_fixture::hybrid_rng();
    for (i, note) in js.outputs().iter().enumerate() {
        let memo = if i == 0 {
            MemoBytes::from_bytes(if firmware { b"Lunch" } else { b"invoice 7" }).unwrap()
        } else {
            MemoBytes::empty()
        };
        wire.extend(note.value().inner().to_le_bytes());
        wire.extend(note.rseed().as_bytes());
        let kind = kinds.get(i).copied().unwrap_or(2);
        let (out, payload, key) = if matches!(kind, 3 | 4) {
            let to = if i == 0 { &recipient } else { &change };
            let (out, payload, key) = zcash_keys::hybrid::delivery::encrypt(
                note,
                memo.as_array(),
                to,
                &ovk,
                [0; 32],
                &mut rng,
            )
            .unwrap();
            (out, payload, Some(key))
        } else {
            let scope = if kind == 0 {
                Scope::Internal
            } else {
                Scope::External
            };
            let (out, payload) = random_output(*note, *memo.as_array(), &a.switched.to_ovk(scope));
            (out, payload, None)
        };
        wire.extend(ironwood_opaque_payload_hash(payload.as_bytes()));
        prefix(&mut wire, memo.as_slice());
        wire.push(kind);
        match kind {
            0 | 4 => {}
            1 => prefix(&mut wire, ua(a.network, note.recipient()).as_bytes()),
            2 => wire.extend(note.recipient().to_raw_address_bytes()),
            3 => prefix(
                &mut wire,
                recipient.encode(a.network.network_type()).as_bytes(),
            ),
            _ => unreachable!(),
        }
        wire.extend(key.into_iter().flatten());
        sealed.push(out);
        payloads.push(payload);
    }
    let encrypted = EncryptedJoinSplit::new(
        JoinSplit {
            nullifiers: js.nullifiers().to_vec(),
            value_balance: ZatBalance::from_i64(js.value_balance()).unwrap(),
            outputs: sealed,
        },
        payloads,
    )
    .unwrap();
    let effects = Effects::new(
        header,
        Zatoshis::from_u64(fee).unwrap(),
        JoinSplitKind::Payment,
        vec![encrypted],
    )
    .unwrap();
    request(3, header, fee as i64, Some(effects.sighash()), &wire)
}

// Fixed BLAKE2b-256 and SigHash from wallet-libraries 9bd2a41c,
// pq_shielded/keystone.rs::hybrid_addresses_match_the_firmware.
#[test]
fn hybrid_addresses_match_the_firmware() {
    let a = Account::derive(Network::Mainnet, 0, &[7; 32]).unwrap();
    let bytes = payment::<2>(&a, true);
    let digest = blake2b_simd::Params::new().hash_length(32).hash(&bytes);
    assert_eq!(
        digest.to_hex().as_str(),
        "f1fc297ea2c0e012c82b4828d7f8a1d23b50bb9ec6b3108a9cad202b5fb5f6fd"
    );
    let review = a.review_pq_shielded(&bytes, 999).unwrap();
    assert_eq!(
        review
            .summary()
            .sighash
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect::<String>(),
        "f3c79f7adc2f887739aa78f574c75c10fe523ce5ec19e08513e4c02ba5d2f39e"
    );
}

#[test]
fn hybrid_upstream_payments_review_and_sign() {
    for (network, name, len) in [
        (Network::Testnet, "hybrid-payment", 2625),
        (Network::Mainnet, "mainnet-hybrid-payment", 2621),
    ] {
        let a = account(network);
        let two = payment::<2>(&a, false);
        super::payment_tests::check_vector(name, two.clone());
        for (bytes, n) in [(two, 2), (payment::<5>(&a, false), 5)] {
            let review = a.review_pq_shielded(&bytes, 999).unwrap();
            let shown = review.summary().clone();
            assert!(shown.hybrid_encrypted);
            assert_eq!(shown.recipient.len(), len);
            assert_eq!(shown.total_inputs, n);
            assert_eq!(shown.change, 100_000);
            assert_eq!(shown.amount + shown.fee, 400_000);
            let token = review.approve(&shown, 0..n).unwrap();
            assert_eq!(a.sign_pq_shielded(token).unwrap().as_bytes().len(), 8954);
        }
    }
}

#[test]
fn hybrid_recipient_rejects_classic_change() {
    let a = account(Network::Testnet);
    let bytes = payment_with_kinds::<2>(&a, false, [3, 0]);
    assert_eq!(
        a.review_pq_shielded(&bytes, 999).unwrap_err(),
        Error::OutputMismatch
    );
}

#[test]
fn classic_recipient_rejects_hybrid_change() {
    let a = account(Network::Testnet);
    let bytes = payment_with_kinds::<2>(&a, false, [1, 4]);
    assert_eq!(
        a.review_pq_shielded(&bytes, 999).unwrap_err(),
        Error::OutputMismatch
    );
}

const FIRST: usize = 55 + 3 + 2 * NOTE;
const ADDRESS_LEN: usize = FIRST + 8 + 32 + 32 + 4 + b"invoice 7".len() + 1;

#[test]
fn hybrid_payment_binds_keys_payloads_address_and_review() {
    let a = account(Network::Testnet);
    let body = payment::<2>(&a, false);
    let review = a.review_pq_shielded(&body, 999).unwrap();
    let mut displayed = review.summary().clone();
    displayed.hybrid_encrypted = false;
    assert!(matches!(
        review.approve(&displayed, 0..2),
        Err(Error::ReviewChanged)
    ));

    let recipient_key = ADDRESS_LEN + 4 + displayed.recipient.len();
    let change = recipient_key + 32;
    let change_key = body.len() - 2 - 32;
    assert_eq!(body[ADDRESS_LEN - 1], 3);
    assert_eq!(body[change_key - 1], 4);
    let reject = |b: &[u8]| a.review_pq_shielded(b, 999).unwrap_err();
    for pos in [FIRST + 40, recipient_key, change + 40, change_key] {
        let mut bad = body.clone();
        bad[pos] ^= 1;
        assert_eq!(reject(&bad), Error::SighashMismatch);
    }
    let mut mislabeled = body.clone();
    mislabeled[ADDRESS_LEN - 1] = 1;
    assert_eq!(reject(&mislabeled), Error::HybridNotSupported);
    let mut swapped = body.clone();
    swapped[recipient_key..recipient_key + 32].copy_from_slice(&body[change_key..change_key + 32]);
    swapped[change_key..change_key + 32].copy_from_slice(&body[recipient_key..recipient_key + 32]);
    assert_eq!(reject(&swapped), Error::SighashMismatch);
    for pos in [recipient_key, change_key] {
        for n in 0..32 {
            assert_eq!(reject(&body[..pos + n]), Error::InvalidWire);
        }
    }
    for pos in [body.len() - 2, body.len() - 1] {
        let mut bad = body.clone();
        bad[pos] = 1;
        assert_eq!(reject(&bad), Error::UnsupportedCoins);
    }
    assert_eq!(
        reject(&[body.as_slice(), &[0]].concat()),
        Error::InvalidWire
    );
}

#[test]
fn hybrid_payment_requires_a_single_canonical_payable_receiver() {
    use zcash_address::unified::{self, Encoding, Receiver, Revision, Uitem, hybrid};
    let a = account(Network::Testnet);
    let body = payment::<2>(&a, false);
    let ua = a
        .review_pq_shielded(&body, 999)
        .unwrap()
        .summary()
        .recipient
        .clone();
    let receiver = PQHybridIronwood::parse(NetworkType::Test, &ua).unwrap();
    let mut raw = receiver.to_bytes();
    raw[hybrid::DATA_OFFSET..].fill(0xff);
    let invalid = hybrid::encode(NetworkType::Test, &raw, false).unwrap();
    let orchard = Receiver::Orchard(receiver.ironwood().to_raw_address_bytes());
    assert!(
        unified::Address::try_from_items(
            Revision::R2,
            vec![
                Uitem::Data(Receiver::PQHybridIronwood(receiver.to_bytes().into())),
                Uitem::Data(orchard.clone())
            ]
        )
        .is_err()
    );
    let mixed = unified::Address::try_from_items(
        Revision::R2,
        vec![
            Uitem::Data(orchard),
            Uitem::Data(Receiver::PqTransparent(unified::PqReceiver::from_bytes(
                [1; 33],
            ))),
        ],
    )
    .unwrap()
    .encode(&NetworkType::Test);
    for (address, expected) in [
        (
            receiver
                .clone()
                .with_pir_discovery(true)
                .encode(NetworkType::Main),
            Error::HybridNotSupported,
        ),
        (
            receiver
                .clone()
                .with_pir_discovery(true)
                .encode(NetworkType::Test),
            Error::HybridNotSupported,
        ),
        (invalid, Error::HybridNotSupported),
        (mixed, Error::HybridNotSupported),
        (ua.to_uppercase(), Error::HybridNotSupported),
        (receiver.encode(NetworkType::Main), Error::NetworkMismatch),
        (
            receiver.encode(NetworkType::Regtest),
            Error::NetworkMismatch,
        ),
    ] {
        let mut bad = body[..ADDRESS_LEN].to_vec();
        prefix(&mut bad, address.as_bytes());
        bad.extend(&body[ADDRESS_LEN + 4 + ua.len()..]);
        assert_eq!(a.review_pq_shielded(&bad, 999).unwrap_err(), expected);
    }
}
