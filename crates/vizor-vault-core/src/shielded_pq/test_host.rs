//! Synthetic wallet side. Encode the private keystone.rs request format,
//! but keep real random payloads for the independent Common sighash oracle.
use super::{Account, Network};
use orchard::{
    Address, Note, NoteVersion,
    hardware_wallet::{JoinSplitNotes, KeyCommitment, KeyCommitmentExtra, OrchardRecoveryNotes},
    keys::{FullViewingKey, SpendingKey},
    note::{RandomSeed, Rho},
    value::NoteValue,
};
use std::num::NonZeroI64;
use vizor_vault_test_host::hwks_fixture::{
    hybrid_output, ironwood_opaque_payload_hash, random_output,
};
use zcash_address::unified::{self, Encoding, Receiver, Revision, Uitem};
use zcash_primitives::transaction::v7::{
    BundleData, BundleId, Envelope, Header, ValuePoolDelta,
    ironwood_joinsplit::{Effects, EncryptedJoinSplit, JoinSplit, JoinSplitKind, OrchardSpend},
};
use zcash_protocol::{
    consensus::{BranchId, NetworkType},
    memo::MemoBytes,
    value::{ZatBalance, Zatoshis},
};
use zip32::Scope;

pub(super) const NOTE: usize = 43 + 8 + 32 + 32;
pub(super) const OUTPUT: usize = 43 + 8 + 32 + 4 + 1 + 4;
pub(super) const SEALED: usize = 32 + 32 + 580 + 80;

pub(super) fn account() -> Account {
    Account::derive(Network::Regtest, 0, &[7; 32]).unwrap()
}

pub(super) fn ua(address: Address) -> String {
    unified::Address::try_from_items(
        Revision::R0,
        vec![Uitem::Data(Receiver::Orchard(
            address.to_raw_address_bytes(),
        ))],
    )
    .unwrap()
    .encode(&NetworkType::Regtest)
}

pub struct Host {
    pub header: Header,
    pub balances: Vec<ValuePoolDelta>,
    pub effects: Vec<BundleData>,
    pub auth: Vec<BundleData>,
    pub notes: Vec<u8>,
    pub commitment: KeyCommitment,
    pub digest: [u8; 32],
}

impl Host {
    pub fn bytes(&self) -> Vec<u8> {
        let envelope = Envelope::new(
            self.header,
            self.balances.clone(),
            self.effects.clone(),
            self.auth.clone(),
        )
        .unwrap();
        let mut tx = vec![];
        envelope.write(&mut tx).unwrap();
        let mut bytes = b"HWKS\x0e\x03".to_vec();
        prefix(&mut bytes, &tx);
        bytes.extend(&self.notes);
        bytes
    }
}

pub(super) fn prefix(out: &mut Vec<u8>, bytes: &[u8]) {
    out.extend((bytes.len() as u32).to_le_bytes());
    out.extend(bytes);
}

pub(super) fn inputs<const N: usize>(
    out: &mut Vec<u8>,
    key: &FullViewingKey,
    version: NoteVersion,
    salt: u8,
) -> [Note; N] {
    std::array::from_fn(|i| {
        let rho = Rho::from_bytes(&[salt + i as u8; 32]).unwrap();
        let seed = RandomSeed::from_bytes([100 + salt + i as u8; 32], &rho).unwrap();
        let to = key.address_at(0u32, Scope::External);
        let value = NoteValue::from_raw(if i == 0 { 500_000 } else { 0 });
        out.extend(to.to_raw_address_bytes());
        out.extend(value.inner().to_le_bytes());
        out.extend(rho.to_bytes());
        out.extend(seed.as_bytes());
        Note::from_parts(to, value, rho, seed, version).unwrap()
    })
}

#[derive(Default)]
pub struct Options {
    pub extra_split: bool,
    pub old: bool,
    pub external: bool,
    pub payment: bool,
    pub missing_change: bool,
    pub underpay: bool,
    pub wrong_address: bool,
    pub oversized_address: bool,
    pub memo: Option<usize>,
    pub overpay: bool,
    pub hybrid: bool,
}

pub fn build(a: &Account, options: Options) -> Host {
    let header = Header {
        consensus_branch_id: BranchId::Nu9.into(),
        expiry_height: 1000,
    };
    let count = 1 + u8::from(options.extra_split);
    let fee = if options.payment {
        120_000 + 72_000 * i64::from(options.extra_split) + 68_000 * i64::from(options.old)
    } else {
        120_000
    } + i64::from(options.overpay)
        - i64::from(options.underpay);
    let released = if options.old { 500_000 } else { 0 };
    let internal = a.switched.address_at(0u32, Scope::Internal);
    let other = FullViewingKey::from(&SpendingKey::from_bytes([19; 32]).unwrap())
        .address_at(0u32, Scope::External);
    let mut notes = vec![count];
    let mut iron = vec![count];
    let mut encrypted = vec![];
    let mut hashes = vec![];
    for j in 0..count {
        notes.extend([10, 2]);
        let spent = inputs::<10>(&mut notes, &a.legacy, NoteVersion::V3, 1 + 10 * j);
        let amount = if j == 0 {
            500_000 + released - fee
        } else {
            500_000
        };
        let pay = if options.payment {
            if options.missing_change {
                amount as u64
            } else {
                90_000 + u64::from(j)
            }
        } else {
            0
        };
        let payee = if j == 0 {
            other
        } else {
            a.legacy.address_at(5u32, Scope::External)
        };
        let mut outputs = [
            (
                if options.external { other } else { internal },
                NoteValue::from_raw(amount as u64 - pay),
                [7 + j; 32],
            ),
            (payee, NoteValue::from_raw(pay), [9 + j; 32]),
        ];
        // First payee matches wallet-libraries' position. The second split
        // swaps positions so review cannot infer ownership from the index.
        let recipient_index = usize::from(j != 0);
        if options.payment && recipient_index == 0 {
            outputs.swap(0, 1);
        }
        let js = JoinSplitNotes::new(&a.legacy, spent, outputs).unwrap();
        iron.extend([10, 2]);
        iron.extend(js.nullifiers().into_iter().flat_map(|nf| nf.to_bytes()));
        iron.extend(js.value_balance().to_le_bytes());
        let mut sealed = vec![];
        let mut payloads = vec![];
        for (i, note) in js.outputs().iter().enumerate() {
            let memo_slot = if options.payment {
                usize::from(i == recipient_index)
            } else {
                i
            };
            let memo = if options.memo == Some(memo_slot) {
                MemoBytes::from_bytes(b"hidden").unwrap()
            } else {
                MemoBytes::empty()
            };
            notes.extend(note.recipient().to_raw_address_bytes());
            notes.extend(note.value().inner().to_le_bytes());
            notes.extend(note.rseed().as_bytes());
            prefix(&mut notes, memo.as_slice());
            let address = if options.payment && i == recipient_index {
                if options.oversized_address {
                    "x".repeat(513)
                } else if options.wrong_address {
                    ua(internal)
                } else {
                    ua(payee)
                }
            } else {
                String::new()
            };
            prefix(&mut notes, address.as_bytes());
            let scope = if note.recipient() == internal {
                Scope::Internal
            } else {
                Scope::External
            };
            let ovk = a.switched.to_ovk(scope);
            let (output, payload) = if options.hybrid && i == 0 {
                hybrid_output(*note, memo.into_bytes(), &ovk)
            } else {
                random_output(*note, memo.into_bytes(), &ovk)
            };
            iron.extend(output.cmx().to_bytes());
            iron.extend(output.ephemeral_key().0);
            iron.extend(output.enc_ciphertext());
            iron.extend(output.out_ciphertext());
            hashes.extend(ironwood_opaque_payload_hash(payload.as_bytes()));
            sealed.push(output);
            payloads.push(payload);
        }
        let js = JoinSplit {
            nullifiers: js.nullifiers().to_vec(),
            value_balance: ZatBalance::from_i64(js.value_balance()).unwrap(),
            outputs: sealed,
        };
        encrypted.push(EncryptedJoinSplit::new(js, payloads).unwrap());
    }
    let first = &encrypted[0].joinsplit().nullifiers[0];
    let extra = KeyCommitmentExtra::for_key_switch(first);
    let commitment = KeyCommitment::derive(&a.legacy, &extra, &a.secret.trapdoor(&extra));
    iron.push(3);
    iron.extend(commitment.to_bytes());
    iron.extend(hashes);

    let mut effects = vec![];
    let mut auth = vec![];
    let mut balances = vec![];
    let mut orchard = vec![];
    let mut delta = |bundle, value| {
        if let Some(value) = NonZeroI64::new(value) {
            balances.push(ValuePoolDelta { bundle, value });
        }
    };
    notes.push(u8::from(options.old));
    if options.old {
        let bundle = BundleId::ORCHARD_KEY_SWITCH;
        let old = inputs(&mut notes, &a.legacy, NoteVersion::V2, 21);
        let spent = OrchardRecoveryNotes::new(&a.legacy, old).unwrap();
        let mut data = vec![1];
        data.extend(spent.nullifiers().into_iter().flat_map(|nf| nf.to_bytes()));
        data.extend(spent.value_balance().to_le_bytes());
        effects.push(BundleData { bundle, data });
        auth.push(BundleData {
            bundle,
            data: vec![2; 32],
        });
        delta(bundle, released);
        orchard.push(OrchardSpend {
            nullifiers: spent.nullifiers(),
            value_balance: Zatoshis::from_nonnegative_i64(released).unwrap(),
        });
    }
    let bundle = BundleId::IRONWOOD_JOINSPLIT;
    delta(bundle, fee - released);
    delta(BundleId::FEE, -fee);
    effects.push(BundleData { bundle, data: iron });
    let mut data = vec![1; 32];
    data.push(0);
    auth.push(BundleData { bundle, data });
    let kind = JoinSplitKind::KeySwitch {
        commitment: commitment.to_bytes(),
        orchard,
    };
    let digest = Effects::new(
        header,
        Zatoshis::from_nonnegative_i64(fee).unwrap(),
        kind,
        encrypted,
    )
    .unwrap()
    .sighash();
    Host {
        header,
        balances,
        effects,
        auth,
        notes,
        commitment,
        digest,
    }
}
