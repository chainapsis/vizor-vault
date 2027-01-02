//! Ironwood payments and verified returns funded by post-quantum coins.

use orchard::{
    Address, Note,
    keys::{FullViewingKey, IncomingViewingKey, PreparedIncomingViewingKey, Scope},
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
};

use super::{CoinOutput, PqAccount, PqError, PqOutputKind, map_parse};

/// The actions of an Ironwood bundle. Upstream pads to two.
pub(crate) const ACTIONS: usize = 2;

/// One output as the chain will show it, borrowed from the request.
#[cfg_attr(test, derive(Debug, PartialEq, Eq))]
pub(super) struct SealedNote<'a> {
    pub(super) nullifier: &'a [u8; 32],
    pub(super) cmx: &'a [u8; 32],
    pub(super) ephemeral_key: &'a [u8; 32],
    pub(super) enc_ciphertext: &'a [u8; ENC_CIPHERTEXT_SIZE],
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

/// Check each ciphertext against its own action, retaining the order of funded outputs.
pub(super) fn check(
    account: &PqAccount,
    pczt: &Pczt,
    notes: &[SealedNote<'_>; ACTIONS],
) -> Result<Vec<CoinOutput>, PqError> {
    if pczt.spends_ironwood_notes().map_err(map_parse)? {
        return Err(PqError::InputCount);
    }
    let mut ivks = Vec::with_capacity(2);
    for bytes in std::iter::once(&account.orchard_viewing_key).chain(&account.switched_viewing_key)
    {
        let key = FullViewingKey::from_bytes(bytes).ok_or(PqError::WrongAccount)?;
        ivks.push([Scope::External, Scope::Internal].map(|scope| key.to_ivk(scope)));
    }
    let keys: Vec<_> = ivks
        .iter()
        .flatten()
        .map(IncomingViewingKey::prepare)
        .collect();
    let outputs = pczt.ironwood_outputs().map_err(map_parse)?;
    let bundle = pczt
        .ironwood_bundle()
        .map_err(map_parse)?
        .ok_or(PqError::Unsupported)?;
    if outputs.is_empty() || bundle.actions().len() != notes.len() {
        return Err(PqError::Unsupported);
    }
    let network = account.params().network_type();
    let mut funded = outputs.iter();
    let mut review = Vec::with_capacity(outputs.len());
    for (action, sealed) in bundle.actions().iter().zip(notes) {
        action.verify_cv_net().map_err(|_| PqError::Unsupported)?;
        action
            .output()
            .verify_note_commitment(action.spend())
            .map_err(|_| PqError::Unsupported)?;
        let value = action.output().value().ok_or(PqError::Unsupported)?.inner();
        let opened = sealed.open(&keys);
        if let Some((note, _, memo)) = &opened {
            // Even a zero-value note opened by this account must have no memo.
            if memo != MemoBytes::empty().as_array() {
                return Err(PqError::UnreviewableMemo);
            }
            if note.value().inner() != value {
                return Err(PqError::Unsupported);
            }
        }
        let declared = action.output().user_address().as_deref();
        if value == 0 {
            // An external note cannot be scanned with the account IVKs.
            if opened.is_none()
                && crate::spend::recover_output_memo(action)
                    .map_err(|_| PqError::Unsupported)?
                    .is_some_and(|memo| {
                        memo.iter().any(|byte| *byte != 0)
                            && *memo != *MemoBytes::empty().as_array()
                    })
            {
                return Err(PqError::UnreviewableMemo);
            }
            if declared.is_some() {
                return Err(PqError::Unsupported);
            }
            continue;
        }
        let output = funded.next().ok_or(PqError::Unsupported)?;
        if let Some(address) = declared {
            crate::verify_user_address(account.network, address, &output.recipient)
                .map_err(|_| PqError::Unsupported)?;
        }
        let kind = if let Some(scope) = ivks
            .iter()
            .find_map(|pair| owned_scope(pair, &output.recipient))
        {
            // A failed scan of our own address cannot become a payment.
            let (_, recipient, _) = opened.ok_or(PqError::Unsupported)?;
            if recipient != output.recipient {
                return Err(PqError::Unsupported);
            }
            match scope {
                Scope::Internal => PqOutputKind::Shielded,
                Scope::External => PqOutputKind::ShieldedReceive,
            }
        } else {
            let memo = crate::spend::recover_output_memo(action)
                .map_err(|_| PqError::Unsupported)?
                .ok_or(PqError::Unsupported)?;
            if *memo != *MemoBytes::empty().as_array() {
                return Err(PqError::UnreviewableMemo);
            }
            PqOutputKind::ShieldedPayment
        };
        review.push(reviewed(output, network, kind, declared)?);
    }
    if funded.next().is_some() {
        return Err(PqError::Unsupported);
    }
    verify_dummy_spends(pczt, &bundle)?;
    Ok(review)
}

/// Padding has its own identity, independent of the account receiving the notes.
fn verify_dummy_spends(pczt: &Pczt, bundle: &orchard::pczt::Bundle) -> Result<(), PqError> {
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

fn reviewed(
    output: &IronwoodOutput,
    network: NetworkType,
    kind: PqOutputKind,
    declared: Option<&str>,
) -> Result<CoinOutput, PqError> {
    let address = match (kind, declared) {
        (PqOutputKind::ShieldedPayment, Some(address)) => address.to_owned(),
        (PqOutputKind::ShieldedPayment, None) => return Err(PqError::Unsupported),
        _ => {
            let receiver = Receiver::Orchard(output.recipient.to_raw_address_bytes());
            unified::Address::try_from_items(Revision::R0, vec![Uitem::Data(receiver)])
                .map_err(|_| PqError::Unsupported)?
                .encode(&network)
        }
    };
    Ok(CoinOutput {
        kind,
        address,
        value: output.value.into_u64(),
        claimed_own_key: false,
        unusual_index: false,
    })
}

fn owned_scope(ivks: &[IncomingViewingKey; 2], address: &Address) -> Option<Scope> {
    ivks.iter()
        .zip([Scope::External, Scope::Internal])
        .find_map(|(ivk, scope)| (ivk.address(address.diversifier()) == *address).then_some(scope))
}

#[cfg(test)]
mod tests {
    use super::*;
    use orchard::keys::SpendingKey;

    fn viewing_key(seed: u8) -> FullViewingKey {
        FullViewingKey::from(
            &SpendingKey::from_zip32_seed(&[seed; 32], 1, zip32::AccountId::ZERO).unwrap(),
        )
    }

    #[test]
    fn owned_notes_display_only_the_verified_receiver() {
        for (scope, kind) in [
            (Scope::External, PqOutputKind::ShieldedReceive),
            (Scope::Internal, PqOutputKind::Shielded),
        ] {
            let output = IronwoodOutput {
                recipient: viewing_key(1).address_at(0u32, scope),
                value: zcash_protocol::value::Zatoshis::from_u64(42).unwrap(),
            };
            let composite = unified::Address::try_from_items(
                Revision::R0,
                vec![
                    Uitem::Data(Receiver::Orchard(output.recipient.to_raw_address_bytes())),
                    Uitem::Data(Receiver::P2pkh([7; 20])),
                ],
            )
            .unwrap()
            .encode(&NetworkType::Test);
            let row = reviewed(&output, NetworkType::Test, kind, Some(&composite)).unwrap();
            assert_eq!(
                row.address,
                crate::orchard_only_address(
                    vizor_vault_protocol::NetworkId::Testnet,
                    &output.recipient
                )
            );
            let external = reviewed(
                &output,
                NetworkType::Test,
                PqOutputKind::ShieldedPayment,
                Some(&composite),
            )
            .unwrap();
            assert_eq!(external.address, composite);
        }
    }

    #[test]
    fn reused_ivks_match_full_viewing_key_address_ownership() {
        let (own, other) = (viewing_key(1), viewing_key(2));
        let ivks = [Scope::External, Scope::Internal].map(|scope| own.to_ivk(scope));
        for index in [0u32, 1, 7, u32::MAX] {
            for scope in [Scope::External, Scope::Internal] {
                let address = own.address_at(index, scope);
                assert_eq!(owned_scope(&ivks, &address), Some(scope));
                assert_eq!(own.scope_for_address(&address), Some(scope));

                let foreign = other.address_at(index, scope);
                assert_eq!(owned_scope(&ivks, &foreign), None);
                assert_eq!(own.scope_for_address(&foreign), None);

                let mimic = other.to_ivk(scope).address(address.diversifier());
                assert_eq!(owned_scope(&ivks, &mimic), None);
                assert_eq!(own.scope_for_address(&mimic), None);
            }
        }
    }
}
