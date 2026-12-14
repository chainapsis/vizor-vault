//! Store-owned approval for one immutable PQ request. Authentication, deadlines
//! and revocation remain with the native session owner.

use super::{NativeLease, SigningRoundApprovalError};
use crate::native_vault::{VaultProcessViewingIdentity, pq_transparent::PqError};
use vault_pq::PqReview;
use vault_protocol::{RequestDigest, ReviewHash, pq_transparent::PqTransparentRequest};

/// One viewing-only prepared request. Neither this value nor its approved
/// successor can be cloned or constructed from a hash alone.
///
/// ```compile_fail
/// fn no_clone(prepared: vault_store::native_operation::PreparedPqOperation) {
///     let _ = prepared.clone();
/// }
/// ```
pub struct PreparedPqOperation {
    request: PqTransparentRequest,
    review: PqReview,
}

impl PreparedPqOperation {
    pub(crate) fn new(
        identity: &VaultProcessViewingIdentity,
        request: PqTransparentRequest,
    ) -> Result<Self, PqError> {
        let review = identity.review_pq_transparent(&request)?;
        Ok(Self { request, review })
    }

    pub fn request(&self) -> &PqTransparentRequest {
        &self.request
    }

    pub fn review(&self) -> &PqReview {
        &self.review
    }

    /// Consumes exactly the reviewed request and grants its one-use lease.
    pub fn approve(
        self,
        observed: ReviewHash,
    ) -> Result<NativePqOperation, SigningRoundApprovalError> {
        if observed != self.review.hash() {
            return Err(SigningRoundApprovalError::BindingMismatch);
        }
        let mut lease = NativeLease([0; 32]);
        // Preserve the former mobile PQ lease's two bounded attempts.
        for _ in 0..2 {
            getrandom::fill(&mut lease.0)
                .map_err(|_| SigningRoundApprovalError::EntropyUnavailable)?;
            if lease.0 != [0; 32] {
                return Ok(NativePqOperation {
                    prepared: self,
                    lease,
                });
            }
        }
        Err(SigningRoundApprovalError::EntropyUnavailable)
    }
}

/// One approved request, consumed by material-backed authorized finish or by
/// rollback. The caller still owns current native authorization and lifecycle.
///
/// ```no_run
/// fn finish_once(
///     material: vault_store::native_vault::VaultMaterial,
///     operation: vault_store::native_operation::NativePqOperation,
///     lease: &[u8; 32],
///     identity: &vault_store::native_vault::VaultProcessViewingIdentity,
/// ) {
///     let _ = material.finish_pq_transparent_authorized(operation, lease, None, identity);
/// }
/// ```
///
/// ```compile_fail
/// fn no_clone(operation: vault_store::native_operation::NativePqOperation) {
///     let _ = operation.clone();
/// }
/// ```
///
/// ```compile_fail
/// fn no_reuse(
///     first: vault_store::native_vault::VaultMaterial,
///     second: vault_store::native_vault::VaultMaterial,
///     operation: vault_store::native_operation::NativePqOperation,
///     lease: &[u8; 32],
///     identity: &vault_store::native_vault::VaultProcessViewingIdentity,
/// ) {
///     let _ = first.finish_pq_transparent_authorized(operation, lease, None, identity);
///     let _ = second.finish_pq_transparent_authorized(operation, lease, None, identity);
/// }
/// ```
pub struct NativePqOperation {
    prepared: PreparedPqOperation,
    lease: NativeLease,
}

impl NativePqOperation {
    pub fn lease_bytes(&self) -> &[u8; 32] {
        &self.lease.0
    }

    pub fn review_hash(&self) -> ReviewHash {
        self.prepared.review.hash()
    }

    pub fn request_digest(&self) -> RequestDigest {
        self.prepared.request.request_digest()
    }

    pub(crate) fn matches_lease(&self, candidate: &[u8; 32]) -> bool {
        self.lease.0 == *candidate
    }

    /// Returns the frozen request/review by move and destroys old authority.
    pub fn into_prepared(self) -> PreparedPqOperation {
        let Self { prepared, lease } = self;
        drop(lease);
        prepared
    }
}
