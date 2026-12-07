//! Review and signing of one experimental post-quantum transparent request.
//!
//! No native entry point calls this module yet. The bridge that does must hold
//! [`PqReviewed`] in the session owner and supply the freshly authorized record
//! and passphrase of the selected wallet, as it does for a signing round.

use crate::{
    VaultNativeStatus,
    display::{self, SigningRoundResponseGeometry},
    experimental_policy::Claim,
    pq_transparent_policy::POLICY,
    selected_network, vault_api,
};
use vault_protocol::{
    Error, NetworkId, ReviewHash,
    pq_transparent::{
        PQ_SIGNATURE_BYTES, PqInputSignature, PqTransparentRequest, PqTransparentResponse,
    },
};
use vault_store::{
    native_vault::{
        VaultMaterial,
        pq_transparent::{PqError, PqReview, VaultPqError},
    },
    passphrase::NativePassphrase,
};

/// One reviewed request with the opt-in it was reviewed under. It signs once.
pub struct PqReviewed {
    claim: Claim,
    request: PqTransparentRequest,
    review: PqReview,
    geometry: SigningRoundResponseGeometry,
}

/// Decodes and checks one request body. Makes no signature.
pub fn review(
    protected_record: &[u8],
    passphrase: Option<&NativePassphrase>,
    body: &[u8],
) -> Result<PqReviewed, VaultNativeStatus> {
    let claim = POLICY.capture(true)?;
    let request = PqTransparentRequest::decode(body).map_err(map_decode)?;
    check_network(&request)?;
    let geometry = projected_geometry(&request)?;
    let review = material(protected_record)?
        .review_pq_transparent(passphrase, &request)
        .map_err(map_refusal)?;
    claim.check()?;
    Ok(PqReviewed {
        claim,
        request,
        review,
        geometry,
    })
}

impl PqReviewed {
    pub fn review(&self) -> &PqReview {
        &self.review
    }

    /// Signs the reviewed request when `approved` is the review the user saw.
    pub fn sign(
        self,
        protected_record: &[u8],
        passphrase: Option<&NativePassphrase>,
        approved: ReviewHash,
    ) -> Result<PqTransparentResponse, VaultNativeStatus> {
        self.claim.check()?;
        check_network(&self.request)?;
        if approved != self.review.hash() {
            return Err(VaultNativeStatus::BindingMismatch);
        }
        let response = material(protected_record)?
            .sign_pq_transparent(passphrase, &self.request, approved)
            .map_err(map_refusal)?;
        self.claim.check()?;
        let geometry = geometry(&response)?;
        if geometry.canonical_bytes != self.geometry.canonical_bytes
            || geometry.fragment_count != self.geometry.fragment_count
        {
            return Err(VaultNativeStatus::ResponseLimit);
        }
        Ok(response)
    }
}

fn check_network(request: &PqTransparentRequest) -> Result<(), VaultNativeStatus> {
    if request.network() != NetworkId::Testnet || selected_network() != NetworkId::Testnet {
        return Err(VaultNativeStatus::NetworkMismatch);
    }
    Ok(())
}

fn material(protected_record: &[u8]) -> Result<VaultMaterial, VaultNativeStatus> {
    vault_api::selected_material(protected_record)
}

/// Every response to a request has one size, known before review.
fn projected_geometry(
    request: &PqTransparentRequest,
) -> Result<SigningRoundResponseGeometry, VaultNativeStatus> {
    let placeholder = PqInputSignature::new(0, &[0; PQ_SIGNATURE_BYTES])
        .and_then(|signature| PqTransparentResponse::new(request, vec![signature]))
        .map_err(|_| VaultNativeStatus::ResponseLimit)?;
    geometry(&placeholder)
}

fn geometry(
    response: &PqTransparentResponse,
) -> Result<SigningRoundResponseGeometry, VaultNativeStatus> {
    display::pq_transparent_response_geometry(response)
        .map_err(|_| VaultNativeStatus::ResponseLimit)
}

fn map_decode(error: Error) -> VaultNativeStatus {
    match error {
        Error::ResourceLimit | Error::PcztTooLarge(_) | Error::EnvelopeTooLarge(_) => {
            VaultNativeStatus::ResourceLimit
        }
        _ => VaultNativeStatus::InvalidInput,
    }
}

fn map_refusal(error: VaultPqError) -> VaultNativeStatus {
    match error {
        VaultPqError::Material(_) => VaultNativeStatus::SigningFailed,
        VaultPqError::Request(error) => match error {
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
        },
    }
}

#[cfg(test)]
mod tests;
