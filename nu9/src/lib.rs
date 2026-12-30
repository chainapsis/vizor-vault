//! Isolated host feasibility spike. No production signer or transport integration.
#![forbid(unsafe_code)]

mod facts;
mod policy;
mod upstream;

pub use facts::{KeySwitchError, Network, Summary};
pub use policy::key_switch::{Approved, Review};
pub use upstream::{Account, MAX_REQUEST_BYTES, Proof};
