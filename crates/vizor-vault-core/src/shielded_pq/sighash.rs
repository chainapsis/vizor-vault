//! Common's Effects::sighash requires full payloads. HWKS supplies only their
//! hashes. Mirror the JoinSplit effect digest and empty-input v7 prefix here,
//! and check against full upstream Effects in the host tests.
use super::{Account, KeySwitchError as Error, facts::Group, rebuild::Transaction, wire::Terms};
use blake2b_simd::{Params, State};
use orchard::{
    bundle::commitments::hash_opaque_payload_hashes,
    hardware_wallet::{KeyCommitment, KeyCommitmentExtra},
    note::Nullifier,
};
use std::{collections::BTreeSet, num::NonZeroI64};
use zcash_primitives::transaction::v7::{BundleData, BundleId, Envelope, Header, ValuePoolDelta};
use zcash_protocol::value::ZatBalance;

const IRON: BundleId = BundleId::IRONWOOD_JOINSPLIT;
const OLD: BundleId = BundleId::ORCHARD_KEY_SWITCH;
// Effect tags in Common are independent of the HWKS message kinds.
const KEY_SWITCH_TAG: u8 = 3;
const PAYMENT_TAG: u8 = 1;

pub(super) fn commitment(account: &Account, first: &Nullifier) -> [u8; 64] {
    let extra = KeyCommitmentExtra::for_key_switch(first);
    KeyCommitment::derive(&account.legacy, &extra, &account.secret.trapdoor(&extra)).to_bytes()
}

fn hash(domain: &[u8; 16]) -> State {
    Params::new().hash_length(32).personal(domain).to_state()
}

fn finish(state: &State) -> [u8; 32] {
    state
        .finalize()
        .as_bytes()
        .try_into()
        .expect("32-byte digest")
}

pub(super) fn verify(
    terms: &Terms,
    tx: &Transaction,
    commitment: Option<&[u8; 64]>,
    spends: &[Group],
) -> Result<[u8; 32], Error> {
    let actual = digest(terms.header, terms.fee, tx, commitment, spends)?;
    if actual != terms.expected {
        return Err(Error::SighashMismatch);
    }
    Ok(actual)
}

pub(super) fn digest(
    header: Header,
    fee: u64,
    tx: &Transaction,
    commitment: Option<&[u8; 64]>,
    spends: &[Group],
) -> Result<[u8; 32], Error> {
    let Transaction { splits, hashes } = tx;
    let mut spent = BTreeSet::new();
    let mut orchard = hash(b"ZTxIdOrchRecHash");
    let mut old_delta = 0;
    for group in spends {
        for nf in group.nullifiers {
            if !spent.insert(nf) {
                return Err(Error::DuplicateNullifier);
            }
            orchard.update(&nf);
        }
        orchard.update(&group.balance.to_le_bytes());
        old_delta += group.balance;
    }
    // At most three money-range-checked groups. Omit zero deltas in v7.
    let iron_delta = splits
        .iter()
        .map(|js| i64::from(js.value_balance))
        .sum::<i64>();
    for value in [iron_delta, old_delta] {
        ZatBalance::from_i64(value).map_err(|_| Error::BalanceMismatch)?;
    }
    if iron_delta + old_delta != fee as i64 {
        return Err(Error::BalanceMismatch);
    }
    let deltas = [
        (OLD, old_delta),
        (IRON, iron_delta),
        (BundleId::FEE, -(fee as i64)),
    ]
    .into_iter()
    .filter_map(|(bundle, v)| NonZeroI64::new(v).map(|value| ValuePoolDelta { bundle, value }))
    .collect();
    // Common consumes only the ordered bundle IDs here. Supply the locally
    // computed effect digests below without serializing payloads or anchors.
    let effects = (!spends.is_empty())
        .then_some(OLD)
        .into_iter()
        .chain([IRON])
        .map(|bundle| BundleData {
            bundle,
            data: Vec::new(),
        })
        .collect();
    let envelope =
        Envelope::new(header, deltas, effects, vec![]).map_err(|_| Error::InvalidShape)?;
    let mut compact = hash(b"ZTxIdIrnJSplCHsh");
    let mut memos = hash(b"ZTxIdIrnJSplMHsh");
    let mut rest = hash(b"ZTxIdIrnJSplNHsh");
    for js in splits {
        for nf in &js.nullifiers {
            if !spent.insert(nf.to_bytes()) {
                return Err(Error::DuplicateNullifier);
            }
            compact.update(&nf.to_bytes());
        }
        rest.update(&[js.nullifiers.len() as u8, js.outputs.len() as u8])
            .update(&js.value_balance.to_i64_le_bytes());
        for output in &js.outputs {
            let (note, tail) = output.enc_ciphertext().split_at(52);
            let (memo, tag) = tail.split_at(512);
            compact
                .update(&output.cmx().to_bytes())
                .update(&output.ephemeral_key().0)
                .update(note);
            memos.update(memo);
            rest.update(tag).update(output.out_ciphertext());
        }
    }
    let payloads =
        hash_opaque_payload_hashes(hashes, splits.iter().map(|js| js.outputs.len()).sum())
            .ok_or(Error::InvalidShape)?;
    let mut iron = hash(b"ZTxIdIrnJSpl_Hsh");
    iron.update(&finish(&compact))
        .update(&finish(&memos))
        .update(&finish(&rest));
    if let Some(commitment) = commitment {
        iron.update(&[KEY_SWITCH_TAG]).update(commitment);
    } else {
        iron.update(&[PAYMENT_TAG]);
    }
    iron.update(payloads.as_bytes());
    let txid = envelope.txid_with_bundle_digests(|b| match b.bundle {
        IRON => Ok(finish(&iron)),
        OLD => Ok(finish(&orchard)),
        _ => Err(Error::InvalidShape),
    })?;
    let mut sig = hash(b"ZcashSigHash_v7_");
    sig.update(&[0]).update(txid.as_ref());
    for empty in [
        b"ZTxTrAmountsHash",
        b"ZTxTrScriptsHash",
        b"ZTxPqSpentOutHsh",
    ] {
        sig.update(&finish(&hash(empty)));
    }
    sig.update(&[IRON.bundle_type.id() as u8, IRON.variant.id() as u8]);
    Ok(finish(&sig))
}
