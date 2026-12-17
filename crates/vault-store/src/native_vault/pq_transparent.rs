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
    ReviewHash,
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
        vault_pq::receive_address(seed, &self.pq_account()?)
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
        vault_pq::review(self.pq_account()?, request)
    }

    fn pq_account(&self) -> Result<vault_pq::PqAccount, PqError> {
        // The PQ projection omits Sapling, so it cannot recompute the UFVK
        // commitment itself. Check the full selected context before projecting.
        let selected = self.signing_account();
        if !self.binding.matches_account(selected.account_context())
            || self.binding.seed_fingerprint != selected.transparent_context().seed_fingerprint()
        {
            return Err(PqError::WrongAccount);
        }
        Ok(vault_pq::PqAccount {
            account_index: self.binding.account_index,
            network: self.binding.network,
            commitment: self.binding.account_commitment,
            seed_fingerprint: self.binding.seed_fingerprint,
            transparent_account: self.binding.transparent_account_pubkey,
            orchard_viewing_key: self.binding.orchard_fvk,
        })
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
        // A valid lease can still belong to a different selected account.
        let selected = &authorized_identity.binding;
        if request.network() != selected.network {
            return Err(VaultPqError::Request(PqError::WrongNetwork));
        }
        if request.account_commitment() != selected.account_commitment {
            return Err(VaultPqError::Request(PqError::WrongAccount));
        }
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

    /// The receive address of the account's first post-quantum key. It needs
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
        // Derive only for the network selected by native authorization.
        if self.network != authorized_identity.binding.network {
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
        let account = identity.pq_account().map_err(VaultPqError::Request)?;
        run(seed.as_slice(), account).map_err(VaultPqError::Request)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::native_vault::{
        VaultDraft, VaultViewingIdentityBinding, seed_derivations_on_this_thread,
    };
    use vault_protocol::{AccountCommitment, NetworkId, RequestId};
    use zeroize::Zeroizing;

    fn material(network: NetworkId) -> VaultMaterial {
        // Published entropy-zero BIP39 vector, never a real wallet.
        let mut words = [0; 24];
        words[23] = 102;
        VaultDraft::restore_for_network(&words, network)
            .unwrap()
            .complete_restore()
            .unwrap()
    }

    #[test]
    fn wrong_network_and_wrong_account_are_distinct_before_seed_derivation() {
        for (network, opposite) in [
            (NetworkId::Mainnet, NetworkId::Testnet),
            (NetworkId::Testnet, NetworkId::Mainnet),
        ] {
            let identity = material(network).process_viewing_identity().unwrap();
            let before = seed_derivations_on_this_thread();
            for (declared, commitment, expected) in [
                (
                    opposite,
                    identity.binding.account_commitment,
                    PqError::WrongNetwork,
                ),
                (
                    network,
                    AccountCommitment::new([7; 32]),
                    PqError::WrongAccount,
                ),
            ] {
                let request = PqTransparentRequest::new(
                    RequestId::new([7; 32]),
                    declared,
                    commitment,
                    b"invalid public test PCZT",
                    &[],
                )
                .unwrap();
                assert_eq!(
                    identity.review_pq_transparent(&request).unwrap_err(),
                    expected
                );
                assert_eq!(
                    material(network)
                        .sign_pq_transparent(None, &identity, &request, ReviewHash::new([0; 32]),)
                        .unwrap_err(),
                    VaultPqError::Request(expected)
                );
                assert_eq!(
                    identity.prepare_pq_transparent(request).err(),
                    Some(expected)
                );
            }
            assert_eq!(seed_derivations_on_this_thread(), before);
        }
    }

    #[test]
    fn material_network_is_checked_before_deriving_keys_or_address() {
        for (network, opposite) in [
            (NetworkId::Mainnet, NetworkId::Testnet),
            (NetworkId::Testnet, NetworkId::Mainnet),
        ] {
            let identity = material(network).into_process_viewing_identity().unwrap();
            let before = seed_derivations_on_this_thread();
            assert_eq!(
                material(opposite)
                    .pq_account_keys(None, &identity)
                    .unwrap_err(),
                VaultPqError::Request(PqError::WrongNetwork)
            );
            assert_eq!(
                material(opposite).pq_receive_address(None, &identity).err(),
                Some(VaultPqError::Request(PqError::WrongNetwork))
            );
            assert_eq!(seed_derivations_on_this_thread(), before);
        }
    }

    #[test]
    fn pq_review_requires_the_selected_viewing_material_before_approval() {
        let request = PqTransparentRequest::decode(include_bytes!(
            "../../../../fixtures/hash-domains-v1/adapter-contracts/pq-inputs/send.request.cbor"
        ))
        .unwrap();
        let network = NetworkId::Testnet;
        let mut identity = material(network).into_process_viewing_identity().unwrap();
        let passphrase = NativePassphrase::from_utf8(Zeroizing::new(b"TREZOR".to_vec())).unwrap();
        let other = material(network)
            .into_process_viewing_identity_with_passphrase(&passphrase)
            .unwrap();
        let selected = identity.binding().clone();
        let before = seed_derivations_on_this_thread();
        identity.prepare_pq_transparent(request.clone()).unwrap();
        let foreign = other.binding();
        for changed in [
            VaultViewingIdentityBinding {
                orchard_fvk: foreign.orchard_fvk,
                ..selected.clone()
            },
            VaultViewingIdentityBinding {
                transparent_account_pubkey: foreign.transparent_account_pubkey,
                ..selected.clone()
            },
            VaultViewingIdentityBinding {
                sapling_dfvk: foreign.sapling_dfvk,
                ..selected.clone()
            },
            VaultViewingIdentityBinding {
                seed_fingerprint: foreign.seed_fingerprint,
                ..selected.clone()
            },
        ] {
            identity.binding = changed;
            assert!(matches!(
                identity.prepare_pq_transparent(request.clone()),
                Err(PqError::WrongAccount)
            ));
            identity.binding = selected.clone();
        }
        identity.prepare_pq_transparent(request).unwrap();
        assert_eq!(seed_derivations_on_this_thread(), before);
    }

    #[test]
    fn fresh_identity_must_match_even_when_the_commitment_and_network_match() {
        let hidden = NativePassphrase::from_utf8(Zeroizing::new(b"TREZOR".to_vec())).unwrap();
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let mut identity = material(network).into_process_viewing_identity().unwrap();
            let before = seed_derivations_on_this_thread();
            assert_eq!(
                material(network)
                    .pq_account_keys(Some(&hidden), &identity)
                    .unwrap_err(),
                VaultPqError::IdentityMismatch
            );
            identity.binding.sapling_dfvk[127] ^= 1;
            assert_eq!(
                material(network).pq_receive_address(None, &identity).err(),
                Some(VaultPqError::IdentityMismatch)
            );
            assert_eq!(seed_derivations_on_this_thread(), before + 2);
        }
    }

    #[test]
    fn approved_finish_checks_lease_and_selection_before_deriving_a_fresh_identity() {
        let request = PqTransparentRequest::decode(include_bytes!(
            "../../../../fixtures/hash-domains-v1/adapter-contracts/pq-inputs/send.request.cbor"
        ))
        .unwrap();
        let network = NetworkId::Testnet;
        let identity = material(network).into_process_viewing_identity().unwrap();
        let other = material(NetworkId::Mainnet)
            .into_process_viewing_identity()
            .unwrap();
        let hidden = NativePassphrase::from_utf8(Zeroizing::new(b"TREZOR".to_vec())).unwrap();
        let hidden_identity = material(network)
            .into_process_viewing_identity_with_passphrase(&hidden)
            .unwrap();
        let approve = || {
            let prepared = identity.prepare_pq_transparent(request.clone()).unwrap();
            let hash = prepared.review().hash();
            prepared.approve(hash).unwrap()
        };
        let before = seed_derivations_on_this_thread();
        let prepared = identity.prepare_pq_transparent(request.clone()).unwrap();
        assert!(matches!(
            prepared.approve(ReviewHash::new([0; 32])),
            Err(crate::native_operation::SigningRoundApprovalError::BindingMismatch)
        ));
        assert_eq!(
            material(network)
                .finish_pq_transparent_authorized(approve(), &[0; 32], None, &identity)
                .unwrap_err(),
            VaultPqError::LeaseMismatch
        );
        let finish = |target, selected: &VaultProcessViewingIdentity, passphrase| {
            let operation = approve();
            let lease = Zeroizing::new(*operation.lease_bytes());
            material(target)
                .finish_pq_transparent_authorized(operation, &lease, passphrase, selected)
        };
        assert_eq!(
            finish(NetworkId::Mainnet, &identity, None).unwrap_err(),
            VaultPqError::Request(PqError::WrongNetwork)
        );
        assert_eq!(
            finish(NetworkId::Mainnet, &other, None).unwrap_err(),
            VaultPqError::Request(PqError::WrongNetwork)
        );
        assert_eq!(
            finish(network, &hidden_identity, Some(&hidden)).unwrap_err(),
            VaultPqError::Request(PqError::WrongAccount)
        );
        assert_eq!(seed_derivations_on_this_thread(), before);
        assert_eq!(
            finish(network, &identity, Some(&hidden)).unwrap_err(),
            VaultPqError::IdentityMismatch
        );
        assert_eq!(seed_derivations_on_this_thread(), before + 1);
        let response = finish(network, &identity, None).unwrap();
        response.verify_binding(&request).unwrap();
        assert_eq!(response.signatures().len(), 1);
        assert_eq!(seed_derivations_on_this_thread(), before + 2);
    }
}
