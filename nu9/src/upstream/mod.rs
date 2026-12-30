mod account_export;
mod authorize;
mod keys;
mod payment;
mod rebuild;
mod sighash;
mod wire;

pub use account_export::SwitchedView;
pub use authorize::{PaymentSignature, Proof};
pub use keys::Account;
pub use wire::MAX_REQUEST_BYTES;

use crate::{KeySwitchError as Error, Review, policy::key_switch};

impl Account {
    /// Supply the trusted local chain tip. HWKS carries neither network nor tip.
    pub fn review(&self, request: &[u8], tip: u32) -> Result<Review, Error> {
        key_switch::network(self.network)?;
        let parsed = wire::parse(request, tip)?;
        key_switch::review(rebuild::facts(self, parsed)?)
    }
}

#[cfg(test)]
mod tests;
