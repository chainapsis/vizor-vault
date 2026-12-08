//! Seed access for experimental post-quantum transparent signing.
//!
//! Unlike a signing round, the review itself needs the seed: no account data
//! names a post-quantum key, so each one is re-derived where it is checked.

use super::{TemporaryAccountExport, VaultError, VaultMaterial};
use crate::passphrase::NativePassphrase;
use vault_protocol::{
    NetworkId, ReviewHash,
    pq_transparent::{PqTransparentRequest, PqTransparentResponse},
};

pub use vault_pq::{PqError, PqOutputKind, PqReview, PqReviewOutput};

#[derive(Debug, PartialEq, Eq)]
pub enum VaultPqError {
    Material(VaultError),
    Request(PqError),
}

impl VaultMaterial {
    /// Checks one request and describes it for approval. Makes no signature.
    pub fn review_pq_transparent(
        &self,
        passphrase: Option<&NativePassphrase>,
        request: &PqTransparentRequest,
    ) -> Result<PqReview, VaultPqError> {
        self.with_pq_seed(passphrase, |seed, account| {
            vault_pq::review(seed, account, request)
        })
    }

    /// Repeats every check, then signs exactly the approved review.
    pub fn sign_pq_transparent(
        self,
        passphrase: Option<&NativePassphrase>,
        request: &PqTransparentRequest,
        approved: ReviewHash,
    ) -> Result<PqTransparentResponse, VaultPqError> {
        self.with_pq_seed(passphrase, |seed, account| {
            vault_pq::sign(seed, account, request, approved)
        })
    }

    fn with_pq_seed<T>(
        &self,
        passphrase: Option<&NativePassphrase>,
        operation: impl FnOnce(&[u8], vault_pq::PqAccount) -> Result<T, PqError>,
    ) -> Result<T, VaultPqError> {
        // Mainnet is refused before a seed exists, as well as by the operation.
        if self.network != NetworkId::Testnet {
            return Err(VaultPqError::Request(PqError::WrongNetwork));
        }
        let seed = match passphrase {
            Some(passphrase) => self.seed_with_passphrase(passphrase),
            None => self.seed(),
        }
        .map_err(VaultPqError::Material)?;
        let export = TemporaryAccountExport::new(
            self.account_export_from_seed(seed.as_slice())
                .map_err(VaultPqError::Material)?,
        );
        let account = vault_pq::PqAccount {
            network: export.export().network,
            commitment: export.export().account_commitment,
        };
        operation(seed.as_slice(), account).map_err(VaultPqError::Request)
    }
}
