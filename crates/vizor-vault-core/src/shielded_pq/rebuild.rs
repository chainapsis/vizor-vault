//! Reconstruct the effects shared by both HWKS v15 request kinds.
use super::{
    Account, KeySwitchError as Error,
    facts::{Facts, Group, Output, Split},
    key_switch, sighash,
    wire::{self, Destination, Reader},
};
use orchard::{
    NoteVersion,
    bundle::commitments::OpaquePayloadHash,
    hardware_wallet::{
        JoinSplitNotes, KEY_SWITCH_INPUTS, KEY_SWITCH_ORCHARD_INPUTS, KEY_SWITCH_OUTPUTS,
        OrchardRecoveryNotes,
    },
    keys::FullViewingKey,
    note_encryption::JoinSplitOutput,
};
use zcash_primitives::transaction::v7::{ironwood_joinsplit::JoinSplit, pq_shielded::FeeInputs};
use zcash_protocol::{consensus::BranchId, memo::MemoBytes, value::ZatBalance};
use zip32::Scope;

#[derive(Default)]
pub(super) struct Transaction {
    pub splits: Vec<JoinSplit>,
    pub hashes: Vec<OpaquePayloadHash>,
}

impl Transaction {
    pub fn split<const N: usize, const M: usize>(
        &mut self,
        account: &Account,
        key: &FullViewingKey,
        r: &mut Reader<'_>,
    ) -> Result<Split, Error> {
        let notes = r.inputs::<N>(NoteVersion::V3)?;
        let fields = (0..M)
            .map(|_| r.output(account))
            .collect::<Result<Vec<_>, _>>()?;
        // Common checks ownership even for padding and derives output rho
        // from the corresponding input nullifier.
        let checked = JoinSplitNotes::new(
            key,
            notes,
            std::array::from_fn::<_, M, _>(|i| fields[i].parts),
        )
        .map_err(|_| Error::InvalidInput)?;
        let mut outputs = Vec::with_capacity(M);
        let mut sealed = Vec::with_capacity(M);
        for (field, note) in fields.into_iter().zip(checked.outputs()) {
            let (scope, recipient) = match field.destination {
                Destination::Change => (Scope::Internal, None),
                Destination::Address(text) => (Scope::External, Some(text)),
                Destination::Padding => (Scope::External, None),
            };
            let ovk = account.switched.to_ovk(scope);
            sealed.push(
                JoinSplitOutput::rebuild(&ovk, *note, *field.memo.as_array())
                    .map_err(|_| Error::OutputMismatch)?,
            );
            self.hashes.push(field.payload);
            outputs.push(Output {
                value: note.value().inner(),
                recipient,
                memo: (field.memo != MemoBytes::empty()).then(|| field.memo.as_slice().to_vec()),
            });
        }
        self.splits.push(JoinSplit {
            nullifiers: checked.nullifiers().to_vec(),
            value_balance: ZatBalance::from_i64(checked.value_balance())
                .map_err(|_| Error::BalanceMismatch)?,
            outputs: sealed,
        });
        Ok(Split {
            inputs: notes
                .iter()
                .zip(checked.nullifiers())
                .map(|(n, nf)| (n.value().inner(), nf.to_bytes()))
                .collect(),
            outputs,
        })
    }
}

pub(super) fn request_id(bytes: &[u8], domain: &[u8; 16]) -> [u8; 32] {
    blake2b_simd::Params::new()
        .hash_length(32)
        .personal(domain)
        .hash(bytes)
        .as_bytes()
        .try_into()
        .expect("32-byte digest")
}

pub(super) fn facts(account: &Account, bytes: &[u8], tip: u32) -> Result<Facts, Error> {
    let (terms, mut r) = wire::start(bytes, b"HWKS\x0f\x01")?;
    key_switch::shape(
        terms.header.consensus_branch_id == u32::from(BranchId::Nu9),
        terms.header.expiry_height,
        tip,
        terms.count,
    )?;
    let mut tx = Transaction::default();
    let mut splits = Vec::with_capacity(terms.count);
    for _ in 0..terms.count {
        if r.array()? != [KEY_SWITCH_INPUTS as u8, KEY_SWITCH_OUTPUTS as u8] {
            return Err(Error::InvalidShape);
        }
        splits.push(tx.split::<KEY_SWITCH_INPUTS, KEY_SWITCH_OUTPUTS>(
            account,
            &account.legacy,
            &mut r,
        )?);
    }
    let count = usize::from(r.byte()?);
    if count > 3 - terms.count {
        return Err(Error::InvalidShape);
    }
    let mut spends = Vec::with_capacity(count);
    for _ in 0..count {
        let inputs = r.inputs::<KEY_SWITCH_ORCHARD_INPUTS>(NoteVersion::V2)?;
        let checked =
            OrchardRecoveryNotes::new(&account.legacy, inputs).map_err(|_| Error::InvalidInput)?;
        spends.push(Group {
            inputs: inputs.each_ref().map(|n| n.value().inner()),
            nullifiers: checked.nullifiers().map(|nf| nf.to_bytes()),
            balance: checked.value_balance(),
        });
    }
    r.end()?;
    let commitment = sighash::commitment(account, &tx.splits[0].nullifiers[0]);
    let rule = FeeInputs::KeySwitch {
        joinsplits: terms.count,
        orchard_spends: count,
    };
    let sighash = sighash::verify(&terms, &tx, Some(&commitment), &spends)?;
    Ok(Facts {
        request_id: request_id(bytes, b"VaultHWKSReview1"),
        network: account.network,
        account: account.index,
        expiry: terms.header.expiry_height,
        splits,
        spends,
        fee: terms.fee,
        rule_min_fee: rule.minimum_fee().ok_or(Error::InvalidShape)?.into_u64(),
        commitment,
        sighash,
    })
}
