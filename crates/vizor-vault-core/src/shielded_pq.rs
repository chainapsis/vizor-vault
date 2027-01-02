//! Bonsai Lite account export and independent HWKS review/authorization.
mod authorize;
mod facts;
mod hybrid;
mod key_switch;
mod keys;
mod payment;
mod pq_shielded;
mod rebuild;
mod review_hash;
mod sighash;
mod wire;

#[cfg(test)]
mod account_tests;
#[cfg(test)]
mod firmware_tests;
#[cfg(test)]
mod hybrid_tests;
#[cfg(test)]
mod key_switch_tests;
#[cfg(test)]
mod payment_tests;
#[cfg(test)]
mod test_host;

pub use authorize::{PaymentSignature, Proof};
pub use facts::{ExternalOutput, KeySwitchError, KeySwitchMode, Network, PaymentSummary, Summary};
pub use key_switch::{ApprovedKeySwitch, KeySwitchReview};
pub use keys::Account;
pub use pq_shielded::{ApprovedPqShieldedPayment, PaymentReview};
pub use review_hash::ReviewedRequest;
pub use wire::MAX_REQUEST_BYTES;

use bonsai_lite::{KeyMode, SigningKey};
use orchard::{
    hardware_wallet::{DeviceSecrets, bonsai_viewing_key},
    keys::{FullViewingKey, SpendingKey},
};
use secp256k1::{Message, ecdsa};
use transparent::keys::{
    AccountPrivKey, AccountPubKey, NonHardenedChildIndex, TransparentKeyScope,
};
use vizor_vault_protocol::{
    AccountExport, NetworkId, RequestFormat, ReviewHash, pq_keys::ShieldedPqKeys,
    signing_round::SigningRoundRequest,
};
use zcash_keys::keys::UnifiedFullViewingKey;
use zeroize::Zeroizing;
use zip32::fingerprint::SeedFingerprint;

use crate::{AccountContext, Error, network_params};

impl From<NetworkId> for Network {
    fn from(network: NetworkId) -> Self {
        match network {
            NetworkId::Mainnet => Self::Mainnet,
            NetworkId::Testnet => Self::Testnet,
        }
    }
}

impl Network {
    fn network_type(self) -> zcash_protocol::consensus::NetworkType {
        use zcash_protocol::consensus::NetworkType;
        match self {
            Self::Mainnet => NetworkType::Main,
            Self::Testnet => NetworkType::Test,
            Self::Regtest => NetworkType::Regtest,
        }
    }
}

fn validate_header(nu9: bool, expiry: u32, tip: u32) -> Result<(), KeySwitchError> {
    if !nu9 {
        return Err(KeySwitchError::UnsupportedConsensusBranch);
    }
    if expiry == 0 || expiry > crate::consensus_branch::MAX_EXPIRY_HEIGHT {
        return Err(KeySwitchError::ExpiryOutOfRange);
    }
    if expiry <= tip {
        return Err(KeySwitchError::ConsensusBranchExpiry);
    }
    Ok(())
}

fn signer(secrets: &mut DeviceSecrets) -> SigningKey {
    SigningKey::from_seed(
        KeyMode::Regular,
        &mut secrets.bonsai_secret,
        secrets.bonsai_public_seed,
    )
}

/// Only the worker holding the Orchard spending key constructs this value.
/// The spending key and the Bonsai signing key never leave that worker.
pub struct PreparedShieldedKeys {
    orchard: Zeroizing<[u8; 96]>,
    keys: Box<ShieldedPqKeys>,
}

impl PreparedShieldedKeys {
    pub fn derive(sk: &SpendingKey) -> Self {
        let mut secrets = DeviceSecrets::derive(sk);
        let public_key = signer(&mut secrets).public_key();
        Self {
            orchard: Zeroizing::new(FullViewingKey::from(sk).to_bytes()),
            keys: Box::new(ShieldedPqKeys {
                public_key,
                trapdoor_secret: Zeroizing::new(secrets.trapdoor_secret.to_bytes()),
                binding_signature: [0; 64],
            }),
        }
    }

    pub fn orchard_fvk(&self) -> &[u8; 96] {
        &self.orchard
    }

    /// Bind only freshly derived material to the local export and its child 0/0.
    pub fn bind(
        mut self,
        seed: &[u8],
        transparent: &AccountPrivKey,
        export: &mut AccountExport,
    ) -> Result<(), Error> {
        let commitment = vizor_vault_protocol::compute_account_commitment(
            export.network,
            export.account_index,
            &export.canonical_ufvk,
        )
        .map_err(|_| Error::InvalidQuantumSafeKey)?;
        let ufvk =
            UnifiedFullViewingKey::decode(&network_params(export.network), &export.canonical_ufvk)
                .map_err(|_| Error::InvalidQuantumSafeKey)?;
        let public = transparent.to_account_pubkey();
        if seed.len() < 32
            || SeedFingerprint::from_seed(seed).map(|fp| fp.to_bytes())
                != Some(*export.seed_fingerprint.as_bytes())
            || ufvk.orchard().map(FullViewingKey::to_bytes) != Some(*self.orchard)
            || ufvk.p2pkh().map(AccountPubKey::serialize) != Some(public.serialize())
            || commitment != export.account_commitment
        {
            return Err(Error::InvalidQuantumSafeKey);
        }
        let index = export
            .checked_index()
            .map_err(|_| Error::InvalidQuantumSafeKey)?;
        if let Some(exported_sapling) = ufvk.sapling() {
            let sapling = crate::inline_key_slot::InlineKeySlot::derive_viewing_key(
                seed,
                crate::coin_type(export.network),
                crate::zip32_account(index),
            );
            if exported_sapling.to_bytes() != sapling.to_bytes() {
                return Err(Error::InvalidQuantumSafeKey);
            }
        }
        let message = binding_message(&self.keys, export);
        let mut secret = transparent
            .derive_external_secret_key(NonHardenedChildIndex::ZERO)
            .map_err(|_| Error::InvalidQuantumSafeKey)?;
        let signature = ecdsa::sign(message, &secret);
        secret.non_secure_erase();
        self.keys.binding_signature = signature.serialize_compact();
        verify(&self.keys, message, &public)?;
        export.shielded_pq_keys = Some(self.keys);
        Ok(())
    }
}

fn binding_message(keys: &ShieldedPqKeys, export: &AccountExport) -> Message {
    Message::from_digest(keys.binding_digest(&export.account_commitment, &export.seed_fingerprint))
}

fn verify(keys: &ShieldedPqKeys, message: Message, public: &AccountPubKey) -> Result<(), Error> {
    let child = public
        .derive_address_pubkey(TransparentKeyScope::EXTERNAL, NonHardenedChildIndex::ZERO)
        .map_err(|_| Error::InvalidQuantumSafeKey)?;
    let signature = ecdsa::Signature::from_compact(&keys.binding_signature)
        .map_err(|_| Error::InvalidQuantumSafeKey)?;
    // libsecp256k1 rejects high-S encodings during verification.
    ecdsa::verify(&signature, message, &child).map_err(|_| Error::InvalidQuantumSafeKey)
}

/// The account has already checked its canonical UFVK and commitment.
pub(crate) fn switched_fvk(
    account: &AccountContext,
    export: &AccountExport,
    keys: &ShieldedPqKeys,
) -> Result<FullViewingKey, Error> {
    let public = AccountPubKey::deserialize(&account.transparent_account_pubkey())
        .map_err(|_| Error::InvalidQuantumSafeKey)?;
    verify(keys, binding_message(keys, export), &public)?;
    bonsai_viewing_key(&account.orchard_fvk, &keys.public_key).ok_or(Error::InvalidQuantumSafeKey)
}

impl Account {
    /// Bind one typed HWKS member to the local export and IndependentReview.
    /// Regtest has no Vault QR network ID and is exercised via raw HWKS.
    pub fn review_request(
        &self,
        context: &crate::AccountContext,
        request: &SigningRoundRequest,
        tip: u32,
    ) -> Result<(ReviewedRequest, ReviewHash), KeySwitchError> {
        if self.network != Network::from(request.network())
            || context.network() != request.network()
        {
            return Err(KeySwitchError::NetworkMismatch);
        }
        if context.account_index().value() != self.index
            || context.account_commitment() != request.account_commitment()
            || context.orchard_fvk.to_bytes() != self.legacy.to_bytes()
            || !context
                .switched_fvk
                .as_ref()
                .is_some_and(|key| key.to_bytes() == self.switched.to_bytes())
        {
            return Err(KeySwitchError::InvalidKey);
        }
        let [child] = request.children() else {
            return Err(KeySwitchError::InvalidShape);
        };
        let bytes = child.request().body();
        let review = match request.format() {
            RequestFormat::HwksKeySwitch => ReviewedRequest::KeySwitch(self.review(bytes, tip)?),
            RequestFormat::HwksPqShielded => {
                ReviewedRequest::PqShielded(self.review_pq_shielded(bytes, tip)?)
            }
            RequestFormat::Pczt => return Err(KeySwitchError::InvalidWire),
        };
        let binding = review.binding(request)?;
        Ok((review, binding))
    }

    /// Supply the trusted local chain tip. HWKS carries neither network nor tip.
    pub fn review(&self, request: &[u8], tip: u32) -> Result<KeySwitchReview, KeySwitchError> {
        key_switch::review(rebuild::facts(self, request, tip)?)
    }
}
