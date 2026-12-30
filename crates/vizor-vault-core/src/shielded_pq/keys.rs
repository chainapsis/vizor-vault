use super::{KeySwitchError as Error, Network, key_switch, signer};
use orchard::{
    hardware_wallet::{DeviceSecrets, TrapdoorSecret, bonsai_viewing_key},
    keys::{FullViewingKey, SpendingKey},
};
use zeroize::Zeroizing;
use zip32::AccountId;

pub struct Account {
    pub(super) network: Network,
    pub(super) index: u32,
    sk: Option<Zeroizing<[u8; 32]>>,
    pub(super) legacy: FullViewingKey,
    pub(super) switched: FullViewingKey,
    pub(super) secret: TrapdoorSecret,
    pub(super) public: Zeroizing<[u8; 36]>,
}

impl Account {
    /// The caller owns the seed and must wipe it. Both test networks use coin type 1.
    pub fn derive(network: Network, index: u32, seed: &[u8]) -> Result<Self, Error> {
        key_switch::network(network)?;
        zip32::fingerprint::SeedFingerprint::from_seed(seed).ok_or(Error::InvalidKey)?;
        let id = AccountId::try_from(index).map_err(|_| Error::InvalidKey)?;
        let sk = SpendingKey::from_zip32_seed(seed, 1, id).map_err(|_| Error::InvalidKey)?;
        let legacy = FullViewingKey::from(&sk);
        let mut secrets = DeviceSecrets::derive(&sk);
        let public = signer(&mut secrets).public_key();
        let switched = bonsai_viewing_key(&legacy, &public).ok_or(Error::InvalidKey)?;
        Ok(Self {
            network,
            index,
            sk: Some(Zeroizing::new(*sk.to_bytes())),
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
        let sk = self.sk.as_ref().ok_or(Error::InvalidKey)?;
        Option::from(SpendingKey::from_bytes(**sk)).ok_or(Error::InvalidKey)
    }
}

impl crate::signing_account::SigningAccountContext {
    /// Rebuild a review from the authenticated viewing export. This temporary
    /// account has no spending key and cannot escape the review call.
    pub fn review_hwks(
        &self,
        request: &vizor_vault_protocol::signing_round::SigningRoundRequest,
        tip: u32,
    ) -> Result<
        (
            super::ReviewedRequest,
            crate::signing_round_verification::SigningRoundReviewBinding,
        ),
        Error,
    > {
        if request.network() == vizor_vault_protocol::NetworkId::Mainnet {
            return Err(Error::MainnetBlockedPendingAudit);
        }
        let context = self.account_context();
        let keys = self
            .account_export()
            .shielded_pq_keys
            .as_ref()
            .ok_or(Error::InvalidKey)?;
        let view = Account {
            network: Network::Testnet,
            index: context.account_index().value(),
            sk: None,
            legacy: context.orchard_fvk.clone(),
            switched: context
                .switched_fvk
                .as_deref()
                .cloned()
                .ok_or(Error::InvalidKey)?,
            secret: TrapdoorSecret::from_bytes(*keys.trapdoor_secret),
            public: Zeroizing::new(keys.public_key),
        };
        let (review, hash) = view.review_request(context, request, tip)?;
        Ok((
            review,
            crate::signing_round_verification::SigningRoundReviewBinding(*hash.as_bytes()),
        ))
    }
}
