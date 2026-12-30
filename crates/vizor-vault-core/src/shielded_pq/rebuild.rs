use super::{
    Account, KeySwitchError as Error,
    facts::{Facts, Group, Output},
    sighash,
    wire::{Reader, Request, TAG},
};
use orchard::{
    Note,
    bundle::commitments::OpaquePayloadHash,
    hardware_wallet::{JoinSplitNotes, OrchardRecoveryNotes},
    note::Nullifier,
    note_encryption::JoinSplitOutput,
};
use zcash_primitives::transaction::v7::{
    BundleType, ironwood_joinsplit::JoinSplit, pq_shielded::FeeInputs,
};
use zcash_protocol::{
    memo::MemoBytes,
    value::{ZatBalance, Zatoshis},
};
use zip32::Scope;

fn group(r: &mut Reader<'_>, notes: &[Note; 10], nfs: [Nullifier; 10]) -> Result<Group, Error> {
    let nullifiers = nfs.map(Nullifier::to_bytes);
    if r.take(320)? != nullifiers.as_flattened() {
        return Err(Error::NullifierMismatch);
    }
    let declared_balance = i64::from_le_bytes(r.array()?);
    ZatBalance::from_i64(declared_balance).map_err(|_| Error::BalanceMismatch)?;
    Ok(Group {
        inputs: notes.each_ref().map(|n| n.value().inner()),
        nullifiers,
        declared_balance,
    })
}

pub(super) fn facts(account: &Account, request: Request) -> Result<Facts, Error> {
    let Request {
        id,
        tx,
        splits,
        spends,
    } = request;
    let fee = tx
        .value_pool_delta(BundleType::FEE)
        .checked_neg()
        .and_then(|v| Zatoshis::from_nonnegative_i64(v).ok())
        .ok_or(Error::BalanceMismatch)?;
    let rule = FeeInputs::KeySwitch {
        joinsplits: splits.len(),
        orchard_spends: spends.len(),
    };
    for delta in tx.value_pool_deltas() {
        ZatBalance::from_i64(delta.value.get()).map_err(|_| Error::BalanceMismatch)?;
    }
    let mut old = Vec::new();
    if let Some(bundle) = tx.effect_bundle(BundleType::ORCHARD) {
        let mut r = Reader(&bundle.data[1..]);
        for inputs in spends {
            let checked = OrchardRecoveryNotes::new(&account.legacy, inputs)
                .map_err(|_| Error::InvalidInput)?;
            old.push(group(&mut r, &inputs, checked.nullifiers())?);
        }
        r.end()?;
    }

    let mut r = Reader(
        &tx.effect_bundle(BundleType::IRONWOOD)
            .ok_or(Error::InvalidShape)?
            .data,
    );
    if usize::from(r.byte()?) != splits.len() {
        return Err(Error::InvalidShape);
    }
    let mut rebuilt = Vec::new();
    let mut groups = Vec::new();
    for split in splits {
        if r.array()? != [10, 2] {
            return Err(Error::InvalidShape);
        }
        // Both upstream constructors check every input against the legacy
        // key, including padding. Old Orchard padding has a special nullifier.
        let checked = JoinSplitNotes::new(
            &account.legacy,
            split.inputs,
            split.outputs.each_ref().map(|o| o.parts),
        )
        .map_err(|_| Error::InvalidInput)?;
        let g = group(&mut r, &split.inputs, checked.nullifiers())?;
        let mut outputs = Vec::new();
        let mut rebuild = |i: usize| -> Result<Output, Error> {
            let note = checked.outputs()[i];
            let memo = &split.outputs[i].memo;
            let internal =
                account.switched.scope_for_address(&note.recipient()) == Some(Scope::Internal);
            let scope = if internal {
                Scope::Internal
            } else {
                Scope::External
            };
            let output =
                JoinSplitOutput::rebuild(&account.switched.to_ovk(scope), note, *memo.as_array())
                    .map_err(|_| Error::OutputMismatch)?;
            let matches = check_ciphertext(&mut r, &output)?;
            outputs.push(output);
            Ok(Output {
                value: note.value().inner(),
                internal,
                recipient: split.outputs[i].address.clone(),
                memo: (*memo != MemoBytes::empty()).then(|| memo.as_slice().to_vec()),
                random_encryption_matches: matches,
            })
        };
        groups.push((g, [rebuild(0)?, rebuild(1)?]));
        rebuilt.push(JoinSplit {
            nullifiers: checked.nullifiers().to_vec(),
            value_balance: ZatBalance::from_i64(checked.value_balance())
                .map_err(|_| Error::BalanceMismatch)?,
            outputs,
        });
    }
    if r.byte()? != TAG {
        return Err(Error::InvalidShape);
    }
    let declared_commitment = r.array()?;
    let commitment = sighash::commitment(account, &rebuilt[0].nullifiers[0]);
    let mut hashes = Vec::new();
    for _ in 0..rebuilt.len() * 2 {
        hashes.push(OpaquePayloadHash::from_bytes(r.take(32)?).ok_or(Error::InvalidWire)?);
    }
    r.end()?;
    Ok(Facts {
        request_id: id,
        network: account.network,
        account: account.index,
        expiry: tx.header().expiry_height,
        splits: groups,
        spends: old,
        ironwood_delta: tx.value_pool_delta(BundleType::IRONWOOD),
        orchard_delta: tx.value_pool_delta(BundleType::ORCHARD),
        fee: fee.into_u64(),
        rule_min_fee: rule.minimum_fee().ok_or(Error::InvalidShape)?.into_u64(),
        commitment,
        declared_commitment,
        sighash: sighash::digest(&tx, &rebuilt, Some(&commitment), &hashes)?,
    })
}

pub(super) fn check_ciphertext(
    r: &mut Reader<'_>,
    output: &JoinSplitOutput,
) -> Result<bool, Error> {
    if r.array()? != output.cmx().to_bytes() || r.array()? != output.ephemeral_key().0 {
        return Err(Error::OutputMismatch);
    }
    let enc = r.take(output.enc_ciphertext().len())?;
    let out = r.take(output.out_ciphertext().len())?;
    Ok(enc == output.enc_ciphertext() && out == output.out_ciphertext())
}
