//! Seed access for experimental post-quantum transparent signing.
//!
//! The review runs on the selected viewing identity alone. No account data names
//! a post-quantum key, so the review reports ownership as the host's claim and
//! signing re-derives each claimed key from the seed before it signs.

use super::{VaultError, VaultMaterial, VaultProcessViewingIdentity};
use crate::passphrase::NativePassphrase;
use vault_protocol::{
    NetworkId, ReviewHash,
    pq_transparent::{PqTransparentRequest, PqTransparentResponse},
};

pub use vault_pq::{PqError, PqOutputKind, PqReview, PqReviewOutput};

#[derive(Debug, PartialEq, Eq)]
pub enum VaultPqError {
    Material(VaultError),
    IdentityMismatch,
    Request(PqError),
}

impl VaultProcessViewingIdentity {
    /// Checks one request without the seed and describes it for approval.
    pub fn review_pq_transparent(
        &self,
        request: &PqTransparentRequest,
    ) -> Result<PqReview, PqError> {
        vault_pq::review(self.pq_account(), request)
    }

    fn pq_account(&self) -> vault_pq::PqAccount {
        vault_pq::PqAccount {
            network: self.binding.network,
            commitment: self.binding.account_commitment,
            seed_fingerprint: self.binding.seed_fingerprint,
        }
    }
}

impl VaultMaterial {
    /// Repeats every check, proves every ownership claim, then signs exactly the
    /// approved review. The freshly derived identity must match the caller's
    /// current native authorization claim.
    pub fn sign_pq_transparent(
        self,
        passphrase: Option<&NativePassphrase>,
        authorized_identity: &VaultProcessViewingIdentity,
        request: &PqTransparentRequest,
        approved: ReviewHash,
    ) -> Result<PqTransparentResponse, VaultPqError> {
        // Mainnet is refused before a seed exists, as well as by the signer.
        if self.network != NetworkId::Testnet {
            return Err(VaultPqError::Request(PqError::WrongNetwork));
        }
        let seed = match passphrase {
            Some(passphrase) => self.seed_with_passphrase(passphrase),
            None => self.seed(),
        }
        .map_err(VaultPqError::Material)?;
        let identity = self
            .process_viewing_identity_from_seed(seed.as_slice())
            .map_err(VaultPqError::Material)?;
        if !authorized_identity.matches(&identity) {
            return Err(VaultPqError::IdentityMismatch);
        }
        vault_pq::sign(seed.as_slice(), identity.pq_account(), request, approved)
            .map_err(VaultPqError::Request)
    }
}
