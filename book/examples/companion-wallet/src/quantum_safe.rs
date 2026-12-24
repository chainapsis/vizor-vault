//! Check the optional post-quantum key in an account QR code.

use transparent::keys::{AccountPubKey, NonHardenedChildIndex, TransparentKeyScope};
use vault_core::signing_account::SigningAccountContext;
use vault_protocol::{AccountExport, pq_keys::ACCOUNT_QR_PQ_KEYS};

use crate::Error;

// ANCHOR: verified_key
/// Returns the key at index 0 after checking that this account signed it.
pub fn verified_key(
    export: &AccountExport,
    context: &SigningAccountContext,
) -> Result<Option<[u8; 40]>, Error> {
    let Some(keys) = &export.pq_keys else {
        return Ok(None);
    };
    // The format has room for ten keys. Vault exports exactly one.
    if keys.public_keys().len() != usize::from(ACCOUNT_QR_PQ_KEYS) {
        return Err(Error::InvalidQuantumSafeKey);
    }
    // The signer is the account's external transparent key 0/0.
    let account_key = context.account_context().transparent_account_pubkey();
    let signer = AccountPubKey::deserialize(&account_key)
        .ok()
        .and_then(|key| {
            key.derive_address_pubkey(TransparentKeyScope::EXTERNAL, NonHardenedChildIndex::ZERO)
                .ok()
        })
        .ok_or(Error::InvalidAccount)?;
    let digest = keys.binding_digest(&export.account_commitment)?;
    let signature = keys
        .binding_signature()
        .and_then(|bytes| secp256k1::ecdsa::Signature::from_compact(bytes).ok())
        .ok_or(Error::InvalidQuantumSafeKey)?;
    // `verify` rejects high-S signatures.
    signature
        .verify(secp256k1::Message::from_digest(digest), &signer)
        .map_err(|_| Error::InvalidQuantumSafeKey)?;
    Ok(Some(keys.public_keys()[0]))
}
// ANCHOR_END: verified_key
