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
use vizor_vault_test_host::hwks_fixture::{
    hybrid_output, ironwood_opaque_payload_hash, random_output,
};
use zcash_address::unified::{self, Encoding, Receiver, Revision, Uitem};
use zcash_primitives::transaction::v7::{
    Header,
    ironwood_joinsplit::{Effects, EncryptedJoinSplit, JoinSplit, JoinSplitKind, OrchardSpend},
};
use zcash_protocol::{
    consensus::{BranchId, NetworkType},
    memo::MemoBytes,
    value::{ZatBalance, Zatoshis},
};
use zip32::Scope;

pub(super) const NOTE: usize = 43 + 8 + 32 + 32;
pub(super) const OUTPUT: usize = 8 + 32 + 32 + 4 + 1 + 1;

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
    pub fee: i64,
    pub notes: Vec<u8>,
    pub commitment: KeyCommitment,
    pub digest: [u8; 32],
}

impl Host {
    pub fn bytes(&self) -> Vec<u8> {
        request(1, self.header, self.fee, Some(self.digest), &self.notes)
    }
}

pub(super) fn request(
    kind: u8,
    header: Header,
    fee: i64,
    digest: Option<[u8; 32]>,
    notes: &[u8],
) -> Vec<u8> {
    let mut bytes = b"HWKS\x0f".to_vec();
    bytes.push(kind);
    bytes.extend(header.consensus_branch_id.to_le_bytes());
    bytes.extend(header.expiry_height.to_le_bytes());
    bytes.extend(fee.to_le_bytes());
    bytes.push(digest.is_some().into());
    bytes.extend(digest.iter().flatten());
    bytes.extend(notes);
    bytes
}

pub(super) fn output(
    out: &mut Vec<u8>,
    note: &Note,
    hash: [u8; 32],
    memo: &MemoBytes,
    address: Option<&str>,
    padding: bool,
) {
    out.extend(note.value().inner().to_le_bytes());
    out.extend(note.rseed().as_bytes());
    out.extend(hash);
    prefix(out, memo.as_slice());
    if let Some(text) = address {
        out.push(1);
        prefix(out, text.as_bytes());
    } else if padding {
        out.push(2);
        out.extend(note.recipient().to_raw_address_bytes());
    } else {
        out.push(0);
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
    let mut values = [0; N];
    values[0] = 500_000;
    notes(out, key, version, salt, values)
}

pub(super) fn notes<const N: usize>(
    out: &mut Vec<u8>,
    key: &FullViewingKey,
    version: NoteVersion,
    salt: u8,
    values: [u64; N],
) -> [Note; N] {
    std::array::from_fn(|i| {
        let rho = Rho::from_bytes(&[salt + i as u8; 32]).unwrap();
        let seed = RandomSeed::from_bytes([100 + salt + i as u8; 32], &rho).unwrap();
        let to = key.address_at(0u32, Scope::External);
        let value = NoteValue::from_raw(values[i]);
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
    pub expiry: Option<u32>,
    pub hybrid_address: bool,
    pub old: bool,
    pub external: bool,
    pub payment: bool,
    pub missing_change: bool,
    pub fee: Option<i64>,
    pub wrong_address: bool,
    pub oversized_address: bool,
    pub memo: Option<usize>,
    pub hybrid: bool,
}

pub fn build(a: &Account, options: Options) -> Host {
    let header = Header {
        consensus_branch_id: BranchId::Nu9.into(),
        expiry_height: options.expiry.unwrap_or(1000),
    };
    let count = 1 + u8::from(options.extra_split);
    let fee = options.fee.unwrap_or(
        120_000 + 72_000 * i64::from(options.extra_split) + 68_000 * i64::from(options.old),
    );
    let released = if options.old { 500_000 } else { 0 };
    let internal = a.switched.address_at(0u32, Scope::Internal);
    let other = FullViewingKey::from(&SpendingKey::from_bytes([19; 32]).unwrap())
        .address_at(0u32, Scope::External);
    let mut notes = vec![count];
    let mut encrypted = vec![];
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
                if options.external || amount as u64 == pay {
                    other
                } else {
                    internal
                },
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
            let address = if options.payment && i == recipient_index {
                if options.hybrid_address {
                    unified::Address::try_from_items(
                        Revision::R2,
                        vec![
                            Uitem::Data(Receiver::Orchard(payee.to_raw_address_bytes())),
                            Uitem::Data(Receiver::Unknown {
                                typecode: 0x05,
                                data: vec![2; 32],
                            }),
                        ],
                    )
                    .unwrap()
                    .encode(&NetworkType::Test)
                } else if options.oversized_address {
                    "x".repeat(513)
                } else if options.wrong_address {
                    ua(internal)
                } else if a.network == Network::Testnet {
                    unified::Address::decode(&ua(payee))
                        .unwrap()
                        .2
                        .encode(&NetworkType::Test)
                } else {
                    ua(payee)
                }
            } else {
                String::new()
            };
            let padding = note.value().inner() == 0 || options.external;
            let scope = if address.is_empty() && !padding {
                Scope::Internal
            } else {
                Scope::External
            };
            let ovk = a.switched.to_ovk(scope);
            let (ciphertext, payload) = if options.hybrid && i == 0 {
                hybrid_output(*note, *memo.as_array(), &ovk)
            } else {
                random_output(*note, *memo.as_array(), &ovk)
            };
            output(
                &mut notes,
                note,
                ironwood_opaque_payload_hash(payload.as_bytes()),
                &memo,
                (!address.is_empty()).then_some(address.as_str()),
                padding,
            );
            sealed.push(ciphertext);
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
    let mut orchard = vec![];
    notes.push(u8::from(options.old));
    if options.old {
        let old = inputs(&mut notes, &a.legacy, NoteVersion::V2, 21);
        let spent = OrchardRecoveryNotes::new(&a.legacy, old).unwrap();
        orchard.push(OrchardSpend {
            nullifiers: spent.nullifiers(),
            value_balance: Zatoshis::from_nonnegative_i64(released).unwrap(),
        });
    }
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
        fee,
        notes,
        commitment,
        digest,
    }
}
