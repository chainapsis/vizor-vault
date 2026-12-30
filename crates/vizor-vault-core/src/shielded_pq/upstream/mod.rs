mod authorize;
mod keys;
mod payment;
mod rebuild;
mod sighash;
mod wire;

pub use authorize::{PaymentSignature, Proof};
pub use keys::Account;
pub use wire::MAX_REQUEST_BYTES;

use crate::shielded_pq::{
    KeySwitchError as Error, KeySwitchReview, Network, ReviewedRequest, policy::key_switch,
};
use vizor_vault_protocol::{
    NetworkId, RequestFormat, ReviewHash, signing_round::SigningRoundRequest,
};

impl Account {
    /// Bind one typed HWKS member to the local export and IndependentReview.
    /// Regtest has no Vault QR network ID and is exercised via raw HWKS.
    pub fn review_request(
        &self,
        context: &crate::AccountContext,
        request: &SigningRoundRequest,
        tip: u32,
    ) -> Result<(ReviewedRequest, ReviewHash), Error> {
        if request.network() == NetworkId::Mainnet {
            return Err(Error::MainnetBlockedPendingAudit);
        }
        if self.network != Network::Testnet
            || context.network() != request.network()
            || context.account_index().value() != self.index
            || context.account_commitment() != request.account_commitment()
            || context.orchard_fvk.to_bytes() != self.legacy.to_bytes()
            || !context
                .switched_fvk
                .as_ref()
                .is_some_and(|key| key.to_bytes() == self.switched.to_bytes())
        {
            return Err(Error::InvalidKey);
        }
        let [child] = request.children() else {
            return Err(Error::InvalidShape);
        };
        let bytes = child.request().body();
        let review = match request.format() {
            RequestFormat::HwksKeySwitch => ReviewedRequest::KeySwitch(self.review(bytes, tip)?),
            RequestFormat::HwksPqShielded => {
                ReviewedRequest::PqShielded(self.review_pq_shielded(bytes, tip)?)
            }
            RequestFormat::Pczt => return Err(Error::InvalidWire),
        };
        let binding = review.binding(request)?;
        Ok((review, binding))
    }

    /// Supply the trusted local chain tip. HWKS carries neither network nor tip.
    pub fn review(&self, request: &[u8], tip: u32) -> Result<KeySwitchReview, Error> {
        key_switch::network(self.network)?;
        let parsed = wire::parse(request, tip, self.network)?;
        key_switch::review(rebuild::facts(self, parsed)?)
    }
}

#[cfg(test)]
mod tests;
