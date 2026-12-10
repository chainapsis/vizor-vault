//! Seed access for experimental post-quantum transparent signing, public keys, the
//! keys an account QR carries and the receive address.
//!
//! The review runs on the selected viewing identity alone. No account data names
//! a post-quantum key, so the review reports ownership of one as the host's claim
//! and signing re-derives each claimed key from the seed before it signs.

use super::{VaultError, VaultMaterial, VaultProcessViewingIdentity};
use crate::passphrase::NativePassphrase;
use vault_protocol::{
    NetworkId, ReviewHash,
    pq_keys::{AccountPqKeys, PqKeysRequest, PqKeysResponse},
    pq_transparent::{PqTransparentRequest, PqTransparentResponse},
};

pub use vault_pq::{PqError, PqOutputKind, PqReview, PqReviewOutput, PqSpend};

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

    /// Checks one request for public keys without the seed. Approval must name
    /// the returned hash.
    pub fn review_pq_keys(&self, request: &PqKeysRequest) -> Result<ReviewHash, PqError> {
        vault_pq::review_keys(self.pq_account(), request)
    }

    fn pq_account(&self) -> vault_pq::PqAccount {
        vault_pq::PqAccount {
            network: self.binding.network,
            commitment: self.binding.account_commitment,
            seed_fingerprint: self.binding.seed_fingerprint,
            transparent_account: self.binding.transparent_account_pubkey,
            orchard_viewing_key: self.binding.orchard_fvk,
        }
    }
}

impl VaultMaterial {
    /// Repeats every check, proves every ownership claim, then signs exactly the
    /// approved review.
    pub fn sign_pq_transparent(
        self,
        passphrase: Option<&NativePassphrase>,
        authorized_identity: &VaultProcessViewingIdentity,
        request: &PqTransparentRequest,
        approved: ReviewHash,
    ) -> Result<PqTransparentResponse, VaultPqError> {
        self.with_pq_seed(passphrase, authorized_identity, |seed, account| {
            vault_pq::sign(seed, account, request, approved)
        })
    }

    /// Repeats every check, then derives exactly the approved public keys.
    pub fn export_pq_keys(
        self,
        passphrase: Option<&NativePassphrase>,
        authorized_identity: &VaultProcessViewingIdentity,
        request: &PqKeysRequest,
        approved: ReviewHash,
    ) -> Result<PqKeysResponse, VaultPqError> {
        self.with_pq_seed(passphrase, authorized_identity, |seed, account| {
            vault_pq::derive_keys(seed, account, request, approved)
        })
    }

    /// The account's first post-quantum public keys, for its account QR. Nothing
    /// is stored.
    pub fn pq_account_keys(
        self,
        passphrase: Option<&NativePassphrase>,
        authorized_identity: &VaultProcessViewingIdentity,
    ) -> Result<AccountPqKeys, VaultPqError> {
        self.with_pq_seed(passphrase, authorized_identity, |seed, account| {
            vault_pq::account_keys(seed, &account)
        })
    }

    /// The Testnet receive address of the account's first post-quantum key. It needs
    /// the seed, so nothing that viewing data holds can make it.
    pub fn pq_receive_address(
        self,
        passphrase: Option<&NativePassphrase>,
        authorized_identity: &VaultProcessViewingIdentity,
    ) -> Result<String, VaultPqError> {
        self.with_pq_seed(passphrase, authorized_identity, |seed, account| {
            vault_pq::receive_address(seed, &account)
        })
    }

    /// The freshly derived identity must match the caller's current native
    /// authorization claim.
    fn with_pq_seed<T>(
        self,
        passphrase: Option<&NativePassphrase>,
        authorized_identity: &VaultProcessViewingIdentity,
        run: impl FnOnce(&[u8], vault_pq::PqAccount) -> Result<T, PqError>,
    ) -> Result<T, VaultPqError> {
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
        run(seed.as_slice(), identity.pq_account()).map_err(VaultPqError::Request)
    }
}
