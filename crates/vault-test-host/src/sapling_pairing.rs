//! Synthetic host contract for a scoped viewing profile. No product UR type.
//! The source account stays on the producer side. The consumer needs a
//! separately trusted pin and never constructs a UFVK from the message.

mod export;
mod wire;

pub use export::{Density, SyntheticExport};

use sapling::keys::FullViewingKey;
use secp256k1::{Message, ecdsa};
use sha2::{Digest, Sha256};
use transparent::keys::{AccountPubKey, NonHardenedChildIndex, TransparentKeyScope};
use vault_core::AccountContext;
use vault_protocol::{AccountCommitment, AccountExport, NetworkId, pq_keys::AccountPqKeys};

const DOMAIN: &[u8] = vault_protocol::hash_domains::ACCOUNT;

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum Error {
    #[error("invalid local source account")]
    Source,
    #[error("candidate exceeds host bounds")]
    Limit,
    #[error("invalid pairing frame")]
    Format,
    #[error("invalid viewing component")]
    Component,
    #[error("inconsistent account commitment")]
    Commitment,
    #[error("unexpected account")]
    Identity,
    #[error("unexpected derivation origin")]
    Origin,
    #[error("unexpected pairing mode")]
    Mode,
    #[error("invalid PQ binding")]
    Binding,
}

type Result<T> = std::result::Result<T, Error>;

/// Expected operation is chosen before reading the frame. A plain scan
/// cannot complete a PQ request or replace previously admitted keys.
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    Plain,
    Quantum,
}

/// Supplied out of band in this experiment. No decoder for pins.
pub struct Pin {
    network: NetworkId,
    id: AccountCommitment,
    fingerprint: [u8; 32],
}

/// Only these four components can enter the candidate identity projection.
pub struct Profile {
    network: NetworkId,
    orchard: [u8; 96],
    transparent: [u8; 65],
    external: [u8; 96],
    internal: [u8; 96],
}

impl Profile {
    pub fn commitment(&self) -> Result<AccountCommitment> {
        let input = self.identity_input()?;
        Ok(AccountCommitment::new(
            Sha256::new()
                .chain_update(DOMAIN)
                .chain_update(input)
                .finalize()
                .into(),
        ))
    }

    pub fn network(&self) -> NetworkId {
        self.network
    }

    pub fn orchard(&self) -> &[u8; 96] {
        &self.orchard
    }

    pub fn transparent(&self) -> &[u8; 65] {
        &self.transparent
    }

    pub fn external(&self) -> &[u8; 96] {
        &self.external
    }

    pub fn internal(&self) -> &[u8; 96] {
        &self.internal
    }

    fn validate(&self) -> Result<AccountPubKey> {
        orchard::keys::FullViewingKey::from_bytes(&self.orchard).ok_or(Error::Component)?;
        for bytes in [&self.external, &self.internal] {
            let key = FullViewingKey::read(&bytes[..]).map_err(|_| Error::Component)?;
            if &key.to_bytes() != bytes {
                return Err(Error::Component);
            }
        }
        // Necessary shape checks only. The independently supplied pin
        // authenticates the exact pair and order.
        if self.external[..32] != self.internal[..32]
            || self.external[32..64] == self.internal[32..64]
        {
            return Err(Error::Component);
        }
        AccountPubKey::deserialize(&self.transparent).map_err(|_| Error::Component)
    }

    fn check_binding(&self, keys: &AccountPqKeys) -> Result<()> {
        let [first, second] = keys.public_keys() else {
            return Err(Error::Binding);
        };
        if first == second {
            return Err(Error::Binding);
        }
        let child = self
            .validate()?
            .derive_address_pubkey(TransparentKeyScope::EXTERNAL, NonHardenedChildIndex::ZERO)
            .map_err(|_| Error::Component)?;
        let digest = keys
            .binding_digest(&self.commitment()?)
            .map_err(|_| Error::Binding)?;
        let signature =
            ecdsa::Signature::from_compact(keys.binding_signature().ok_or(Error::Binding)?)
                .map_err(|_| Error::Binding)?;
        let mut normalized = signature;
        normalized.normalize_s();
        if normalized != signature {
            return Err(Error::Binding);
        }
        ecdsa::verify(&signature, Message::from_digest(digest), &child).map_err(|_| Error::Binding)
    }
}

/// Producer projection of a locally restored synthetic account. Never
/// forwards an existing UFVK-based signature into a different ID domain.
pub struct Projection {
    profile: Profile,
    fingerprint: [u8; 32],
}

impl Projection {
    pub fn from_local(source: &AccountExport) -> Result<Self> {
        source.checked_index().map_err(|_| Error::Source)?;
        let account = AccountContext::from_ufvk(
            source.network,
            source.local_ufvk().map_err(|_| Error::Source)?,
            source.account_commitment,
        )
        .map_err(|_| Error::Source)?;
        let sapling = account.sapling_views();
        let profile = Profile {
            network: source.network,
            orchard: account.orchard_fvk_bytes(),
            transparent: account.transparent_account_pubkey(),
            external: sapling.fvk().to_bytes(),
            internal: sapling.to_internal_fvk().to_bytes(),
        };
        profile.validate()?;
        Ok(Self {
            profile,
            fingerprint: *source.seed_fingerprint.as_bytes(),
        })
    }

    pub fn profile(&self) -> &Profile {
        &self.profile
    }

    /// Models a trusted comparison with a separately restored producer.
    pub fn pin(&self) -> Result<Pin> {
        Ok(Pin {
            id: self.profile.commitment()?,
            network: self.profile.network,
            fingerprint: self.fingerprint,
        })
    }

    pub fn encode(&self, name: Option<&str>, reissued: Option<&AccountPqKeys>) -> Result<Vec<u8>> {
        if let Some(keys) = reissued {
            self.profile.check_binding(keys)?;
        }
        wire::encode(self, name, reissued)
    }
}

/// Returned only after the whole frame and the expected operation match.
/// The optional name is untrusted presentation metadata.
pub struct Admission<'a> {
    profile: Profile,
    name: Option<&'a str>,
    keys: Option<AccountPqKeys>,
}

impl<'a> Admission<'a> {
    pub fn profile(&self) -> &Profile {
        &self.profile
    }

    pub fn display_name(&self) -> Option<&'a str> {
        self.name
    }

    pub fn pq_keys(&self) -> Option<&AccountPqKeys> {
        self.keys.as_ref()
    }

    pub fn verify(frame: &'a [u8], trusted: &Pin, mode: Mode) -> Result<Self> {
        let (projection, name, keys) = wire::decode(frame)?;
        let profile = projection.profile;
        if profile.network != trusted.network || profile.commitment()? != trusted.id {
            return Err(Error::Identity);
        }
        if projection.fingerprint != trusted.fingerprint {
            return Err(Error::Origin);
        }
        match (mode, &keys) {
            (Mode::Plain, None) => {
                profile.validate()?;
            }
            (Mode::Quantum, Some(k)) => profile.check_binding(k)?,
            _ => return Err(Error::Mode),
        }
        Ok(Self {
            profile,
            name,
            keys,
        })
    }
}

/// Display inputs decoded by the scanning side, before any trusted pin
/// is supplied. No viewing component, label or raw body is display data.
#[cfg(test)]
pub(crate) fn scan_comparison(
    frame: &[u8],
) -> Result<(NetworkId, AccountCommitment, [u8; 32], Mode)> {
    let (projection, _, keys) = wire::decode(frame)?;
    Ok((
        projection.profile.network,
        projection.profile.commitment()?,
        projection.fingerprint,
        if keys.is_some() {
            Mode::Quantum
        } else {
            Mode::Plain
        },
    ))
}
