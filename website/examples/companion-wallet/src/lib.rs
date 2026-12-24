//! The wallet side of a Vizor Vault integration, in the smallest useful form.
//!
//! The integration book quotes this crate, so everything it shows compiles.

pub mod pairing;
pub mod quantum_safe;
pub mod signing;
pub mod transport;

use std::fmt;

/// What can go wrong, without any key, address or transaction bytes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Error {
    /// The frame or message is not one this step accepts.
    Protocol,
    /// The camera session hit a resource limit. Start a new scan.
    ScanLimit,
    /// The account belongs to another network.
    WrongNetwork,
    /// The account's viewing key or commitment is not acceptable.
    InvalidAccount,
    /// The post-quantum key is not signed by this account.
    InvalidQuantumSafeKey,
    /// Vault would refuse this request.
    Request(RequestRefusal),
    /// The response does not belong to this request, or a signature is wrong.
    InvalidResponse,
    /// The original transaction does not match the reviewed request.
    OriginalMismatch,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RequestRefusal {
    TooLarge,
    Network,
    Expiry,
    Unsupported,
    PoolPolicy,
    Invalid,
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{self:?}")
    }
}

impl std::error::Error for Error {}

// ANCHOR: transport_errors
impl From<vault_protocol::Error> for Error {
    fn from(error: vault_protocol::Error) -> Self {
        use vault_protocol::Error as E;
        match error {
            E::ResourceLimit
            | E::UniqueFragmentLimit
            | E::IngestAttemptLimit
            | E::CumulativeByteLimit
            | E::SessionTimedOut => Self::ScanLimit,
            E::PcztTooLarge(_) | E::EnvelopeTooLarge(_) | E::FragmentCountLimit(_) => {
                Self::Request(RequestRefusal::TooLarge)
            }
            _ => Self::Protocol,
        }
    }
}
// ANCHOR_END: transport_errors
