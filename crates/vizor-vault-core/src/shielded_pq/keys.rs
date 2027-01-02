use super::{KeySwitchError as Error, Network, signer};
use crate::inline_key_slot::{InlineKeySlot, OrchardNode};
use orchard::{
    hardware_wallet::{DeviceSecrets, TrapdoorSecret, bonsai_viewing_key},
    keys::{FullViewingKey, SpendingKey},
};
use zcash_protocol::consensus::NetworkConstants;
use zeroize::Zeroizing;
use zip32::{AccountId, ChildIndex};

type KeySlot = InlineKeySlot<SpendingKey>;

fn checked_key<'a>(slot: &'a mut KeySlot, bytes: &[u8; 32]) -> Result<&'a SpendingKey, Error> {
    Ok(slot.write(
        SpendingKey::from_bytes(*bytes)
            .into_option()
            .ok_or(Error::InvalidKey)?,
    ))
}

fn derive_key<'a>(
    slot: &'a mut KeySlot,
    seed: &[u8],
    coin_type: u32,
    id: AccountId,
) -> Result<&'a SpendingKey, Error> {
    // Each step borrows a distinct erasing slot, including the master.
    let mut master = InlineKeySlot::empty();
    let mut node = master.write(OrchardNode::master(&[seed]));
    let mut children: [_; 3] = std::array::from_fn(|_| InlineKeySlot::empty());
    for (child, index) in children.iter_mut().zip([32, coin_type, u32::from(id)]) {
        checked_key(&mut KeySlot::empty(), node.parts().0)?;
        node = child.write(node.derive_child(ChildIndex::hardened(index)));
    }
    checked_key(slot, node.parts().0)
}

pub struct Account {
    pub(super) network: Network,
    pub(super) index: u32,
    sk: Option<Box<Zeroizing<[u8; 32]>>>,
    pub(super) legacy: FullViewingKey,
    pub(super) switched: FullViewingKey,
    pub(super) secret: TrapdoorSecret,
    pub(super) public: Zeroizing<[u8; 36]>,
}

impl Account {
    /// The caller owns the seed and must wipe it.
    pub fn derive(network: Network, index: u32, seed: &[u8]) -> Result<Self, Error> {
        zip32::fingerprint::SeedFingerprint::from_seed(seed).ok_or(Error::InvalidKey)?;
        let id = AccountId::try_from(index).map_err(|_| Error::InvalidKey)?;
        let mut slot = KeySlot::empty();
        let sk = derive_key(&mut slot, seed, network.network_type().coin_type(), id)?;
        let mut stored_sk = Box::new(Zeroizing::new([0; 32]));
        stored_sk.copy_from_slice(sk.to_bytes());
        let legacy = FullViewingKey::from(sk);
        let mut secrets = DeviceSecrets::derive(sk);
        let public = signer(&mut secrets).public_key();
        let switched = bonsai_viewing_key(&legacy, &public).ok_or(Error::InvalidKey)?;
        Ok(Self {
            network,
            index,
            legacy,
            switched,
            secret: secrets.trapdoor_secret.clone(),
            sk: Some(stored_sk),
            public: Zeroizing::new(public),
        })
    }

    pub fn public_key(&self) -> &[u8; 36] {
        &self.public
    }

    pub(super) fn spending_key<'a>(&self, slot: &'a mut KeySlot) -> Result<&'a SpendingKey, Error> {
        checked_key(slot, self.sk.as_ref().ok_or(Error::InvalidKey)?)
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
        let context = self.account_context();
        let keys = self
            .account_export()
            .shielded_pq_keys
            .as_ref()
            .ok_or(Error::InvalidKey)?;
        let view = Account {
            network: context.network().into(),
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
