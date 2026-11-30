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

/// Derives the single current O+S+T profile for documented public fixture material.
pub fn account_from_seed(
    network: vault_protocol::NetworkId,
    seed: &[u8],
) -> Result<vault_protocol::AccountExport> {
    let params = match network {
        vault_protocol::NetworkId::Mainnet => zcash_protocol::consensus::Network::MainNetwork,
        vault_protocol::NetworkId::Testnet => zcash_protocol::consensus::Network::TestNetwork,
    };
    let canonical = crate::fixture::canonical_vault_ufvk(&params, seed, zip32::AccountId::ZERO)?;
    Ok(vault_protocol::AccountExport::new(
        network,
        0,
        vault_protocol::SeedFingerprint::new(
            zip32::fingerprint::SeedFingerprint::from_seed(seed)
                .ok_or_else(|| anyhow::anyhow!("public fixture seed length"))?
                .to_bytes(),
        ),
        canonical,
    )?)
}

/// Encodes the exact current native payment review for public fixture producers.
pub fn review_json(
    review: &vault_core::spend_v2::SpendReviewV2,
    hash: &[u8; 32],
) -> Result<Vec<u8>> {
    crate::schema2_review::encode(review, hash)
}
