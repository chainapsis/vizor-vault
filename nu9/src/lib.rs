//! Isolated host feasibility spike. No production signer or transport integration.
#![forbid(unsafe_code)]

mod facts;
mod policy;
mod upstream;

pub use facts::{
    AccountBinding, KeySwitchError, Network, PaymentSummary, ReceiveAddresses, ShieldedExport,
    Summary,
};
pub use policy::key_switch::{Approved, Review};
pub use policy::pq_shielded::{ApprovedPqShieldedPayment, PaymentReview};
pub use upstream::{Account, MAX_REQUEST_BYTES, PaymentSignature, Proof, SwitchedView};
