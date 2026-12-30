//! Common's Effects::sighash requires full payloads. HWKS supplies only their
//! hashes. Mirror the JoinSplit effect digest and empty-input v7 prefix here,
//! and check against full upstream Effects in the host tests.
use super::{
    Account, KeySwitchError as Error,
    wire::{IRON, OLD, TAG},
};
use blake2b_simd::{Params, State};
use orchard::{
    bundle::commitments::{OpaquePayloadHash, hash_opaque_payload_hashes},
    hardware_wallet::{KeyCommitment, KeyCommitmentExtra},
    note::Nullifier,
};
use zcash_primitives::transaction::v7::{Envelope, ironwood_joinsplit::JoinSplit};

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

pub(super) fn digest(
    tx: &Envelope,
    splits: &[JoinSplit],
    commitment: Option<&[u8; 64]>,
    hashes: &[OpaquePayloadHash],
) -> Result<[u8; 32], Error> {
    let mut compact = hash(b"ZTxIdIrnJSplCHsh");
    let mut memos = hash(b"ZTxIdIrnJSplMHsh");
    let mut rest = hash(b"ZTxIdIrnJSplNHsh");
    for js in splits {
        for nf in &js.nullifiers {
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
        iron.update(&[TAG]).update(commitment);
    } else {
        iron.update(&[super::payment::TAG]);
    }
    iron.update(payloads.as_bytes());
    let txid = tx.txid_with_bundle_digests(|b| match b.bundle {
        IRON => Ok(finish(&iron)),
        // All Orchard spends were matched byte-for-byte. Omit the one-byte count.
        OLD => Ok(finish(hash(b"ZTxIdOrchRecHash").update(&b.data[1..]))),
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
