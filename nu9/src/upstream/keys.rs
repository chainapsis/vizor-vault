use super::Error;
use crate::{Network, policy::key_switch};
use bonsai::{KeyMode, SigningKey};
use orchard::{
    hardware_wallet::{DeviceSecrets, TrapdoorSecret, bonsai_viewing_key},
    keys::{FullViewingKey, SpendingKey},
};
use zeroize::Zeroizing;
use zip32::{AccountId, fingerprint::SeedFingerprint};

pub struct Account {
    pub(super) network: Network,
    pub(super) index: u32,
    pub(super) fingerprint: Zeroizing<[u8; 32]>,
    sk: Zeroizing<[u8; 32]>,
    pub(super) legacy: FullViewingKey,
    pub(super) switched: FullViewingKey,
    pub(super) secret: TrapdoorSecret,
    pub(super) public: Zeroizing<[u8; 36]>,
}

impl Account {
    /// The caller owns the seed and must wipe it. Both test networks use coin type 1.
    pub fn derive(network: Network, index: u32, seed: &[u8]) -> Result<Self, Error> {
        key_switch::network(network)?;
        let fingerprint = SeedFingerprint::from_seed(seed).ok_or(Error::InvalidKey)?;
        let id = AccountId::try_from(index).map_err(|_| Error::InvalidKey)?;
        let sk = SpendingKey::from_zip32_seed(seed, 1, id).map_err(|_| Error::InvalidKey)?;
        let legacy = FullViewingKey::from(&sk);
        let public = signer(&sk).public_key();
        let switched = bonsai_viewing_key(&legacy, &public).ok_or(Error::InvalidKey)?;
        Ok(Self {
            network,
            index,
            fingerprint: Zeroizing::new(fingerprint.to_bytes()),
            sk: Zeroizing::new(*sk.to_bytes()),
            legacy,
            switched,
            secret: TrapdoorSecret::from_spending_key(&sk),
            public: Zeroizing::new(public),
        })
    }

    pub fn public_key(&self) -> &[u8; 36] {
        &self.public
    }

    pub(super) fn spending_key(&self) -> Result<SpendingKey, Error> {
        Option::from(SpendingKey::from_bytes(*self.sk)).ok_or(Error::InvalidKey)
    }
}

pub(super) fn signer(sk: &SpendingKey) -> SigningKey {
    let mut secrets = DeviceSecrets::derive(sk);
    SigningKey::from_seed(
        KeyMode::Regular,
        &mut secrets.bonsai_secret,
        secrets.bonsai_public_seed,
    )
}
