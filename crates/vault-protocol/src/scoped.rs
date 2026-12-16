//! Account zero's wire projection. Only local projection ever sees a DFVK.
use super::{
    AccountCommitment, AccountExport, Error, NetworkId, VaultAccountIndex, domain_hash,
    hash_domains, validate_ufvk,
};
use crate::map_codec::{digest, start, uint};
use minicbor::{Decoder, Encoder, encode::Write};
use sapling::{keys::FullViewingKey, zip32::DiversifiableFullViewingKey};
use secp256k1::{Message, ecdsa};
use transparent::keys::{AccountPubKey, NonHardenedChildIndex, TransparentKeyScope};
use zcash_address::unified::{Container, Encoding, Fvk, Revision, Ufvk, Uitem};
use zcash_protocol::consensus::NetworkType;
use zeroize::{Zeroize, Zeroizing};

/// Viewing data is private. No Debug, text serialization, or DFVK reconstruction.
#[derive(Clone, PartialEq, Eq)]
pub struct ScopedProfile {
    orchard: [u8; 96],
    transparent: [u8; 65],
    external: [u8; 96],
    internal: [u8; 96],
}

impl Drop for ScopedProfile {
    fn drop(&mut self) {
        self.orchard.zeroize();
        self.transparent.zeroize();
        self.external.zeroize();
        self.internal.zeroize();
    }
}

// The Sapling reader assumes RedJubjub accepts the input while evaluating
// its subgroup check. Reject malformed encodings before that conversion.
fn validate_ak(bytes: &[u8]) -> Result<(), Error> {
    let ak: [u8; 32] = bytes[..32].try_into().map_err(|_| Error::CborShape)?;
    redjubjub::VerificationKey::<redjubjub::SpendAuth>::try_from(ak)
        .map_err(|_| Error::CborShape)?;
    Ok(())
}

impl ScopedProfile {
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

    pub(crate) fn project(network: NetworkId, text: &str) -> Result<Self, Error> {
        validate_ufvk(text)?;
        let invalid = || Error::InvalidCanonicalUfvk;
        let expected = match network {
            NetworkId::Mainnet => NetworkType::Main,
            NetworkId::Testnet => NetworkType::Test,
        };
        let (net, rev, key) = Ufvk::decode(text).map_err(|_| invalid())?;
        if net != expected
            || rev != Revision::R0
            || Zeroizing::new(key.encode(&net)).as_str() != text
        {
            return Err(invalid());
        }
        let [
            Uitem::Data(Fvk::P2pkh(t)),
            Uitem::Data(Fvk::Sapling(s)),
            Uitem::Data(Fvk::Orchard(o)),
        ] = key.items_as_parsed()
        else {
            return Err(invalid());
        };
        validate_ak(s).map_err(|_| invalid())?;
        let dfvk = DiversifiableFullViewingKey::from_bytes(s).ok_or_else(invalid)?;
        let profile = Self {
            orchard: *o,
            transparent: *t,
            external: dfvk.fvk().to_bytes(),
            internal: dfvk.to_internal_fvk().to_bytes(),
        };
        profile.validate()?;
        Ok(profile)
    }

    fn validate(&self) -> Result<AccountPubKey, Error> {
        orchard::keys::FullViewingKey::from_bytes(&self.orchard).ok_or(Error::CborShape)?;
        for slot in [&self.external, &self.internal] {
            validate_ak(slot)?;
            let key = FullViewingKey::read(&slot[..]).map_err(|_| Error::CborShape)?;
            if key.to_bytes() != *slot {
                return Err(Error::CborShape);
            }
        }
        if self.external[..32] != self.internal[..32]
            || self.external[32..64] == self.internal[32..64]
        {
            return Err(Error::CborShape);
        }
        AccountPubKey::deserialize(&self.transparent).map_err(|_| Error::CborShape)
    }

    pub(crate) fn encode<W: Write>(&self, e: &mut Encoder<W>) -> Result<(), Error> {
        start(e, 6)?;
        uint(e, 2, 1)?;
        digest(e, 3, &self.orchard)?;
        digest(e, 4, &self.transparent)?;
        digest(e, 5, &self.external)?;
        digest(e, 6, &self.internal)?;
        uint(e, 7, 1)
    }

    pub(crate) fn decode(bytes: &[u8]) -> Result<Self, Error> {
        fn part<const N: usize>(d: &mut Decoder<'_>, k: u8) -> Result<[u8; N], Error> {
            if d.u8().ok() != Some(k) {
                return Err(Error::CborShape);
            }
            d.bytes()
                .map_err(|_| Error::CborShape)?
                .try_into()
                .map_err(|_| Error::InvalidFixedLength { expected: N })
        }
        let mut d = Decoder::new(bytes);
        if d.map().ok() != Some(Some(6)) || d.u8().ok() != Some(2) || d.u8().ok() != Some(1) {
            return Err(Error::CborShape);
        }
        let profile = Self {
            orchard: part(&mut d, 3)?,
            transparent: part(&mut d, 4)?,
            external: part(&mut d, 5)?,
            internal: part(&mut d, 6)?,
        };
        if d.u8().ok() != Some(7) || d.u8().ok() != Some(1) || d.position() != bytes.len() {
            return Err(Error::CborShape);
        }
        profile.validate()?;
        Ok(profile)
    }

    pub fn commitment(&self, network: NetworkId) -> Result<AccountCommitment, Error> {
        let mut e = Encoder::new(super::sensitive::SensitiveWriter::with_capacity(376));
        start(&mut e, 3)?;
        uint(&mut e, 2, network as u64)?;
        uint(&mut e, 3, 0)?;
        super::map_codec::key(&mut e, 5)?;
        self.encode(&mut e)?;
        let bytes = e.into_writer().finish().map_err(|_| Error::CborEncode)?;
        Ok(AccountCommitment::new(domain_hash(
            hash_domains::ACCOUNT,
            &bytes,
        )))
    }
}

impl AccountExport {
    /// Rebuild a Wallet record from its four fixed viewing components.
    /// Verify the resulting ID against an independent pin before use.
    pub fn from_scoped(
        network: NetworkId,
        index: u32,
        fingerprint: super::SeedFingerprint,
        orchard: [u8; 96],
        transparent: [u8; 65],
        external: [u8; 96],
        internal: [u8; 96],
    ) -> Result<Self, Error> {
        VaultAccountIndex::try_from(index)?;
        let profile = ScopedProfile {
            orchard,
            transparent,
            external,
            internal,
        };
        profile.validate()?;
        Ok(Self {
            network,
            account_index: index,
            seed_fingerprint: fingerprint,
            account_commitment: profile.commitment(network)?,
            local: None,
            profile: Box::new(profile),
            display_name: None,
            pq_keys: None,
        })
    }

    pub fn profile(&self) -> &ScopedProfile {
        &self.profile
    }
    /// A decoded account cannot be promoted to local signing material.
    pub fn local_ufvk(&self) -> Result<&str, Error> {
        self.local.as_deref().ok_or(Error::InvalidCanonicalUfvk)
    }

    pub fn clear_local(&mut self) {
        self.local.zeroize();
    }

    pub fn check_profile(&self) -> Result<(), Error> {
        VaultAccountIndex::try_from(self.account_index)?;
        if self.profile.commitment(self.network)? != self.account_commitment {
            return Err(Error::AccountCommitmentMismatch);
        }
        if let Some(local) = &self.local
            && ScopedProfile::project(self.network, local)? != *self.profile
        {
            return Err(Error::AccountCommitmentMismatch);
        }
        if let Some(keys) = &self.pq_keys {
            let [first, second] = keys.public_keys() else {
                return Err(Error::CborShape);
            };
            if first == second {
                return Err(Error::CborShape);
            }
            let child = self
                .profile
                .validate()?
                .derive_address_pubkey(TransparentKeyScope::EXTERNAL, NonHardenedChildIndex::ZERO)
                .map_err(|_| Error::CborShape)?;
            let digest = keys.binding_digest(&self.account_commitment)?;
            let sig =
                ecdsa::Signature::from_compact(keys.binding_signature().ok_or(Error::CborShape)?)
                    .map_err(|_| Error::CborShape)?;
            let mut low = sig;
            low.normalize_s();
            if low != sig {
                return Err(Error::CborShape);
            }
            ecdsa::verify(&sig, Message::from_digest(digest), &child)
                .map_err(|_| Error::CborShape)?;
        }
        Ok(())
    }

    /// Compare against independently selected values, never against
    /// values copied from the scanned body. The mode is exact.
    pub fn verify_pairing(
        &self,
        network: NetworkId,
        id: AccountCommitment,
        origin: super::SeedFingerprint,
        quantum: bool,
    ) -> Result<(), Error> {
        self.check_profile()?;
        if self.network != network
            || self.account_commitment != id
            || self.seed_fingerprint != origin
            || self.pq_keys.is_some() != quantum
        {
            return Err(Error::AccountCommitmentMismatch);
        }
        Ok(())
    }
}
