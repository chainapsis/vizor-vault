//! Value that a payment shields, which must stay in the account.
//!
//! Upstream checks the values a request states against the commitments that the
//! signature covers. It does not know whose address an output pays. So the account's own
//! viewing key must open every note that holds value, as a wallet that scans the chain
//! will. That proves the note ours, and that a restored wallet finds it.

use orchard::{
    Address, Note,
    keys::{FullViewingKey, PreparedIncomingViewingKey, Scope},
    note::{ExtractedNoteCommitment, Nullifier},
    note_encryption::{CompactAction, IronwoodDomain},
};
use pczt::v3::{IronwoodOutput, Pczt};
use zcash_address::unified::{self, Encoding as _, Receiver, Revision, Uitem};
use zcash_note_encryption::{
    ENC_CIPHERTEXT_SIZE, EphemeralKeyBytes, ShieldedOutput, try_note_decryption,
};
use zcash_protocol::{
    consensus::{NetworkType, Parameters},
    memo::MemoBytes,
    value::Zatoshis,
};

use crate::{PqAccount, PqError, PqOutputKind, PqReviewOutput, map_parse};

/// The actions of an Ironwood bundle. Upstream pads to two.
pub(crate) const ACTIONS: usize = 2;

/// One output as the chain will show it, borrowed from the request.
#[cfg_attr(test, derive(Debug, PartialEq, Eq))]
pub(crate) struct SealedNote<'a> {
    pub(crate) nullifier: &'a [u8; 32],
    pub(crate) cmx: &'a [u8; 32],
    pub(crate) ephemeral_key: &'a [u8; 32],
    pub(crate) enc_ciphertext: &'a [u8; ENC_CIPHERTEXT_SIZE],
}

impl ShieldedOutput<IronwoodDomain, ENC_CIPHERTEXT_SIZE> for SealedNote<'_> {
    fn ephemeral_key(&self) -> EphemeralKeyBytes {
        EphemeralKeyBytes(*self.ephemeral_key)
    }

    fn cmstar_bytes(&self) -> [u8; 32] {
        *self.cmx
    }

    fn enc_ciphertext(&self) -> &[u8; ENC_CIPHERTEXT_SIZE] {
        self.enc_ciphertext
    }
}

impl SealedNote<'_> {
    /// Opens the note if one of the keys can. Accepts only a version 3 note plaintext
    /// that matches the commitment and the ephemeral key.
    fn open(&self, keys: &[PreparedIncomingViewingKey]) -> Option<(Note, Address, [u8; 512])> {
        let action = CompactAction::from_parts(
            Nullifier::from_bytes(self.nullifier).into_option()?,
            ExtractedNoteCommitment::from_bytes(self.cmx).into_option()?,
            EphemeralKeyBytes(*self.ephemeral_key),
            *self.enc_ciphertext.first_chunk()?,
        );
        let domain = IronwoodDomain::for_compact_action(&action);
        keys.iter()
            .find_map(|key| try_note_decryption(&domain, key, self))
    }
}

/// Reviews what an Ironwood bundle shields, and refuses a bundle that does anything else.
pub(crate) fn check(
    account: &PqAccount,
    pczt: &Pczt,
    notes: &[SealedNote<'_>; ACTIONS],
) -> Result<Vec<PqReviewOutput>, PqError> {
    if pczt.spends_ironwood_notes().map_err(map_parse)? {
        return Err(PqError::InputCount);
    }
    let key =
        FullViewingKey::from_bytes(&account.orchard_viewing_key).ok_or(PqError::WrongAccount)?;
    let keys = [Scope::External, Scope::Internal].map(|scope| key.to_ivk(scope).prepare());
    let mut ours = Vec::new();
    for (note, recipient, memo) in notes.iter().filter_map(|note| note.open(&keys)) {
        // The review shows no memo, so there must be none, even where there is no value.
        if memo != *MemoBytes::empty().as_array() {
            return Err(PqError::Unsupported);
        }
        let value = note.value().inner();
        // Padding.
        if value == 0 {
            continue;
        }
        ours.push(IronwoodOutput {
            recipient,
            value: Zatoshis::from_u64(value).map_err(|_| PqError::Amounts)?,
        });
    }
    // Anything more that upstream finds pays someone else.
    if ours.is_empty() || ours != pczt.ironwood_outputs().map_err(map_parse)? {
        return Err(PqError::Unsupported);
    }
    verify_dummy_spends(pczt)?;
    let network = account.params().network_type();
    ours.iter()
        .map(|output| reviewed(output, network))
        .collect()
}

/// Padding has its own identity, independent of the account receiving the notes.
fn verify_dummy_spends(pczt: &Pczt) -> Result<(), PqError> {
    let bundle = pczt
        .ironwood_bundle()
        .map_err(map_parse)?
        .ok_or(PqError::Unsupported)?;
    for (index, action) in bundle.actions().iter().enumerate() {
        let spend = action.spend();
        spend
            .verify_nullifier(None)
            .map_err(|_| PqError::Unsupported)?;
        spend.verify_rk(None).map_err(|_| PqError::Unsupported)?;
        let signature = spend
            .spend_auth_sig()
            .as_ref()
            .ok_or(PqError::Unsupported)?;
        let sighash = pczt.ironwood_sighash(index).map_err(map_parse)?;
        spend
            .rk()
            .verify(&sighash, signature)
            .map_err(|_| PqError::Malformed)?;
    }
    Ok(())
}

fn reviewed(output: &IronwoodOutput, network: NetworkType) -> Result<PqReviewOutput, PqError> {
    let receiver = Receiver::Orchard(output.recipient.to_raw_address_bytes());
    let address = unified::Address::try_from_items(Revision::R0, vec![Uitem::Data(receiver)])
        .map_err(|_| PqError::Unsupported)?;
    Ok(PqReviewOutput {
        kind: PqOutputKind::Shielded,
        address: address.encode(&network),
        value: output.value.into_u64(),
        claimed_own_key: false,
        unusual_index: false,
    })
}
