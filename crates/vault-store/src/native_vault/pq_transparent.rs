//! Seed access for experimental post-quantum transparent signing, the keys an
//! account QR carries and the receive address.
//!
//! The review runs on the selected viewing identity alone. No account data names
//! a post-quantum key, so the review reports ownership of one as the host's claim
//! and signing re-derives each claimed key from the seed before it signs.
//!
//! A request and a hash alone must not expose a raw material signer.
//!
//! ```compile_fail
//! fn raw_finish_is_private(
//!     material: vault_store::native_vault::VaultMaterial,
//!     identity: &vault_store::native_vault::VaultProcessViewingIdentity,
//!     request: &vault_protocol::pq_transparent::PqTransparentRequest,
//!     review: vault_protocol::ReviewHash,
//! ) {
//!     let _ = material.sign_pq_transparent(None, identity, request, review);
//! }
//! ```

use super::{VaultError, VaultMaterial, VaultProcessViewingIdentity};
use crate::native_operation::{NativePqOperation, PreparedPqOperation};
use crate::passphrase::NativePassphrase;
use vault_protocol::{
    NetworkId, ReviewHash,
    pq_keys::AccountPqKeys,
    pq_transparent::{PqTransparentRequest, PqTransparentResponse},
};

pub use vault_pq::{
    PqAction, PqError, PqOutputKind, PqOutputRole, PqReview, PqReviewOutput, PqSpend,
};

#[derive(Debug, PartialEq, Eq)]
pub enum VaultPqError {
    Material(VaultError),
    LeaseMismatch,
    IdentityMismatch,
    Request(PqError),
}

impl VaultProcessViewingIdentity {
    pub(super) fn pq_receive_address_from_seed(&self, seed: &[u8]) -> Result<String, PqError> {
        vault_pq::receive_address(seed, &self.pq_account())
    }

    /// Prepares the immutable request without secret material or signing authority.
    pub fn prepare_pq_transparent(
        &self,
        request: PqTransparentRequest,
    ) -> Result<PreparedPqOperation, PqError> {
        PreparedPqOperation::new(self, request)
    }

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
            transparent_account: self.binding.transparent_account_pubkey,
            orchard_viewing_key: self.binding.orchard_fvk,
        }
    }
}

impl VaultMaterial {
    /// Consumes approved authority and checks its lease before deriving a seed.
    /// The existing signer then repeats review and ownership validation against
    /// the freshly derived identity matched to native authorization.
    pub fn finish_pq_transparent_authorized(
        self,
        operation: NativePqOperation,
        lease: &[u8; 32],
        passphrase: Option<&NativePassphrase>,
        authorized_identity: &VaultProcessViewingIdentity,
    ) -> Result<PqTransparentResponse, VaultPqError> {
        if !operation.matches_lease(lease) {
            return Err(VaultPqError::LeaseMismatch);
        }
        let prepared = operation.into_prepared();
        self.sign_pq_transparent(
            passphrase,
            authorized_identity,
            prepared.request(),
            prepared.review().hash(),
        )
    }

    /// Repeats every check, proves every ownership claim, then signs exactly the
    /// approved review.
    fn sign_pq_transparent(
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

#[cfg(test)]
mod tests {
    use super::*;
    use crate::native_vault::{VaultDraft, seed_derivations_on_this_thread};
    use vault_protocol::{AccountCommitment, RequestId};

    #[test]
    fn raw_pq_mainnet_refusal_precedes_seed_derivation() {
        // Published entropy-zero BIP39 vector, never a real wallet.
        let mut words = [0; 24];
        words[23] = 102;
        let material = VaultDraft::restore_for_network(&words, NetworkId::Mainnet)
            .unwrap()
            .complete_restore()
            .unwrap();
        let identity = material.process_viewing_identity().unwrap();
        let request = PqTransparentRequest::new(
            RequestId::new([7; 32]),
            NetworkId::Testnet,
            AccountCommitment::new([7; 32]),
            b"invalid public test PCZT",
            &[],
        )
        .unwrap();
        let before = seed_derivations_on_this_thread();
        assert_eq!(
            material
                .sign_pq_transparent(None, &identity, &request, ReviewHash::new([0; 32]))
                .err(),
            Some(VaultPqError::Request(PqError::WrongNetwork))
        );
        assert_eq!(seed_derivations_on_this_thread(), before);
    }
}
