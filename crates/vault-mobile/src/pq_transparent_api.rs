//! One experimental post-quantum transparent payment inside the round owner.
//!
//! [`crate::round_api`] owns the scan, session, lease, lifetime and cleanup of
//! this request, as it does for a signing round. This module supplies only what
//! differs: admission, the review and the signature.

use crate::{
    VaultNativeStatus, experimental_policy::Claim, pq_transparent_policy::POLICY, selected_network,
};
use vault_protocol::{
    NetworkId, ReviewHash,
    pq_transparent::{
        PQ_SIGNATURE_BYTES, PqInputSignature, PqTransparentRequest, PqTransparentResponse,
    },
};
use vault_store::{
    native_vault::{
        VaultMaterial, VaultProcessViewingIdentity,
        pq_transparent::{PqError, PqReview, VaultPqError},
    },
    passphrase::NativePassphrase,
};
use zeroize::Zeroizing;

/// Refuses a scanned request by its header, before its body is collected.
pub(crate) fn admit_scan() -> Result<(), VaultNativeStatus> {
    POLICY.capture(true)?;
    require_testnet(selected_network())
}

fn require_testnet(network: NetworkId) -> Result<(), VaultNativeStatus> {
    if network != NetworkId::Testnet {
        return Err(VaultNativeStatus::NetworkMismatch);
    }
    Ok(())
}

/// One reviewed request. Its ownership claims are proven only by [`Self::sign`].
pub(crate) struct PqPrepared {
    request: PqTransparentRequest,
    review: PqReview,
}

impl PqPrepared {
    /// Reviews a request without the seed, under the opt-in it returns.
    pub(crate) fn new(
        identity: &VaultProcessViewingIdentity,
        request: PqTransparentRequest,
    ) -> Result<(Self, Claim), VaultNativeStatus> {
        let claim = POLICY.capture(true)?;
        require_testnet(selected_network())?;
        let review = identity
            .review_pq_transparent(&request)
            .map_err(map_review)?;
        claim.check()?;
        Ok((Self { request, review }, claim))
    }

    pub(crate) fn request(&self) -> &PqTransparentRequest {
        &self.request
    }

    pub(crate) fn review(&self) -> &PqReview {
        &self.review
    }

    /// Every response to a request has one size, known before review.
    pub(crate) fn projected_response_bytes(&self) -> Result<usize, VaultNativeStatus> {
        PqInputSignature::new(0, &[0; PQ_SIGNATURE_BYTES])
            .and_then(|signature| PqTransparentResponse::new(&self.request, vec![signature]))
            .and_then(|response| response.encode())
            .map(|canonical| canonical.len())
            .map_err(|_| VaultNativeStatus::ResponseLimit)
    }

    /// Signs the approved review after proving every ownership claim in it.
    pub(crate) fn sign(
        self,
        material: VaultMaterial,
        passphrase: Option<&NativePassphrase>,
        identity: &VaultProcessViewingIdentity,
    ) -> Result<PqSigned, VaultNativeStatus> {
        require_testnet(selected_network())?;
        let review = self.review.hash();
        let response = material
            .sign_pq_transparent(passphrase, identity, &self.request, review)
            .map_err(map_signing)?;
        let canonical = response
            .encode()
            .map_err(|_| VaultNativeStatus::ResponseLimit)?;
        Ok(PqSigned {
            response,
            canonical,
            review,
        })
    }
}

/// One signed response and the review it was approved under.
pub(crate) struct PqSigned {
    response: PqTransparentResponse,
    canonical: Zeroizing<Vec<u8>>,
    review: ReviewHash,
}

impl PqSigned {
    pub(crate) fn response(&self) -> &PqTransparentResponse {
        &self.response
    }

    pub(crate) fn canonical(&self) -> &[u8] {
        &self.canonical
    }

    pub(crate) fn review(&self) -> ReviewHash {
        self.review
    }
}

fn map_review(error: PqError) -> VaultNativeStatus {
    match error {
        PqError::WrongNetwork => VaultNativeStatus::NetworkMismatch,
        PqError::WrongAccount
        | PqError::Funding
        | PqError::KeyOrigin
        | PqError::NotOwned
        | PqError::ReviewChanged => VaultNativeStatus::BindingMismatch,
        PqError::ResourceLimit => VaultNativeStatus::ResourceLimit,
        PqError::Unsupported | PqError::InputCount => VaultNativeStatus::UnsupportedRequest,
        PqError::ExpiryOutOfRange => VaultNativeStatus::ExpiryOutOfRange,
        PqError::ExpiresBeforeActivation => VaultNativeStatus::ConsensusBranchExpiry,
        PqError::Malformed | PqError::Outpoint | PqError::Amounts => {
            VaultNativeStatus::InvalidInput
        }
        PqError::Signing => VaultNativeStatus::SigningFailed,
    }
}

/// After authorization, `BindingMismatch` means that the protected record is not
/// the selected vault. A false claim in the request is not that fault.
fn map_signing(error: VaultPqError) -> VaultNativeStatus {
    match error {
        VaultPqError::IdentityMismatch => VaultNativeStatus::BindingMismatch,
        VaultPqError::Request(PqError::WrongNetwork) => VaultNativeStatus::NetworkMismatch,
        VaultPqError::Material(_) | VaultPqError::Request(_) => VaultNativeStatus::SigningFailed,
    }
}
