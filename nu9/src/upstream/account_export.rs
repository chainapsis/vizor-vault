use super::{Account, Error};
use crate::{AccountBinding, ReceiveAddresses, ShieldedExport, policy::account_export};
use bip32::{
    ChildNumber, XPrv,
    secp256k1::ecdsa::{
        Signature, VerifyingKey,
        signature::hazmat::{PrehashSigner, PrehashVerifier},
    },
};
use orchard::{hardware_wallet::bonsai_viewing_key, keys::FullViewingKey};
use sha2::{Digest, Sha256};
use zeroize::Zeroizing;
use zip32::{Scope, fingerprint::SeedFingerprint};

fn addresses(key: &FullViewingKey, index: u32) -> ReceiveAddresses {
    ReceiveAddresses {
        external: key
            .address_at(index, Scope::External)
            .to_raw_address_bytes(),
        internal: key
            .address_at(index, Scope::Internal)
            .to_raw_address_bytes(),
    }
}

impl Account {
    /// Sign only locally derived material. The commitment and child public key
    /// must come from the caller's trusted canonical account export.
    pub fn export_shielded(
        &self,
        seed: &[u8],
        binding: &AccountBinding,
    ) -> Result<ShieldedExport, Error> {
        if *self.fingerprint != binding.seed_fingerprint
            || SeedFingerprint::from_seed(seed)
                .ok_or(Error::InvalidKey)?
                .to_bytes()
                != *self.fingerprint
        {
            return Err(Error::InvalidKey);
        }
        // Both allowed networks use coin type 1. XPrv uses k256's drop-wiped
        // SigningKey for the account and all intermediate private keys.
        let mut key = XPrv::new(seed).map_err(|_| Error::InvalidKey)?;
        for (index, hardened) in [
            (44, true),
            (1, true),
            (self.index, true),
            (0, false),
            (0, false),
        ] {
            let child = ChildNumber::new(index, hardened).map_err(|_| Error::InvalidKey)?;
            key = key.derive_child(child).map_err(|_| Error::InvalidKey)?;
        }
        if key.public_key().to_bytes() != binding.transparent_external_zero {
            return Err(Error::InvalidKey);
        }
        let mut export = ShieldedExport {
            bonsai_lite_pk: *self.public_key(),
            trapdoor_secret: self.secret.to_bytes(),
            binding_signature: [0; 64],
        };
        let sig: Signature = key
            .private_key()
            .sign_prehash(&export.digest(binding))
            .map_err(|_| Error::SigningFailed)?;
        export.binding_signature = sig.normalize_s().to_bytes().into();
        export.verify_binding(binding)?;
        Ok(export)
    }

    pub fn address_check(&self, index: u32, companion: &ReceiveAddresses) -> Result<(), Error> {
        account_export::address_check(&addresses(&self.switched, index), companion)
    }
}

/// A verified companion view, with no spending authority.
pub struct SwitchedView(Zeroizing<[u8; 96]>);

impl SwitchedView {
    pub fn as_bytes(&self) -> &[u8; 96] {
        &self.0
    }

    pub fn addresses(&self, index: u32) -> ReceiveAddresses {
        addresses(
            &FullViewingKey::from_bytes(&self.0).expect("validated switched FVK"),
            index,
        )
    }
}

impl ShieldedExport {
    fn digest(&self, binding: &AccountBinding) -> [u8; 32] {
        Sha256::new()
            .chain_update(account_export::DOMAIN)
            .chain_update(binding.account_commitment)
            .chain_update(binding.seed_fingerprint)
            .chain_update(account_export::SCHEME_PROFILE)
            .chain_update(self.bonsai_lite_pk)
            .chain_update(&self.trapdoor_secret[..])
            .finalize()
            .into()
    }

    pub fn verify_binding(&self, binding: &AccountBinding) -> Result<(), Error> {
        let key = VerifyingKey::from_sec1_bytes(&binding.transparent_external_zero)
            .map_err(|_| Error::InvalidKey)?;
        let signature =
            Signature::from_slice(&self.binding_signature).map_err(|_| Error::InvalidBinding)?;
        if signature != signature.normalize_s() {
            return Err(Error::InvalidBinding);
        }
        key.verify_prehash(&self.digest(binding), &signature)
            .map_err(|_| Error::InvalidBinding)
    }

    /// The legacy FVK must be from the same trusted UFVK as the binding.
    pub fn companion_view(
        &self,
        binding: &AccountBinding,
        legacy: &[u8; 96],
    ) -> Result<SwitchedView, Error> {
        self.verify_binding(binding)?;
        let legacy = FullViewingKey::from_bytes(legacy).ok_or(Error::InvalidKey)?;
        let switched =
            bonsai_viewing_key(&legacy, &self.bonsai_lite_pk).ok_or(Error::InvalidKey)?;
        Ok(SwitchedView(Zeroizing::new(switched.to_bytes())))
    }
}
