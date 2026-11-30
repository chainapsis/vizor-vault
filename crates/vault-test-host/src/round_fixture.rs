//! Current single-member round adapter for public synthetic host fixtures.
use anyhow::Result;
use vault_core::signing_round_verification::SigningRoundLimits;
use vault_protocol::SigningRequest;
use vault_protocol::logical_manifest::{
    LogicalManifestChild, LogicalManifestRound, LogicalOperationId, LogicalSigningManifest,
};
use vault_protocol::signing_round::{SigningRoundRequest, SigningRoundRequestChild};

pub fn single_request(request: SigningRequest) -> Result<SigningRoundRequest> {
    let manifest = LogicalSigningManifest::new(
        LogicalOperationId::new(*request.request_digest.as_bytes()),
        request.network,
        request.account_commitment,
        vec![LogicalManifestChild::new(
            0,
            request.request_id,
            request.request_digest,
        )],
        vec![LogicalManifestRound::new(0, 0, 1)],
        vec![],
    )?;
    Ok(SigningRoundRequest::round_zero(
        manifest,
        vec![SigningRoundRequestChild::new(0, request)],
    )?)
}

pub fn limits() -> SigningRoundLimits {
    SigningRoundLimits::new(40, 4096, 96, 8 * 1024 * 1024, 8 * 1024 * 1024, 40)
        .expect("nonzero fixture limits")
}
