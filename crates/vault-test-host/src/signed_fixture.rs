//! End-to-end synthetic signing fixture across protocol, signer core, and host.

use anyhow::{Context, Result, ensure};
use vault_core::{AccountContext, Policy, validate_signing_request};
use vault_protocol::{
    AccountCapabilities, AccountExport, Message, NetworkId, RequestId, SeedFingerprint,
    SigningRequest, SigningResponse,
};

use crate::{
    finalization::{FinalizedTransaction, verify_and_finalize},
    fixture::{FixtureBuild, SYNTHETIC_SENDER_SEED, SYNTHETIC_VAULT_SEED},
};

pub struct SignedFixture {
    pub account_export: AccountExport,
    pub request: SigningRequest,
    pub review: vault_core::Review,
    pub response: SigningResponse,
    pub finalized: FinalizedTransaction,
    pub account_wire: Vec<u8>,
    pub request_wire: Vec<u8>,
    pub response_wire: Vec<u8>,
}

pub fn sign_fixture(fixture: &FixtureBuild) -> Result<SignedFixture> {
    sign_for_seed(fixture, &SYNTHETIC_SENDER_SEED)
}

pub fn sign_vault_fixture(fixture: &FixtureBuild) -> Result<SignedFixture> {
    sign_vault_fixture_for_network(fixture, NetworkId::Testnet)
}

/// Signs the public entropy-zero vault fixture for the selected network.
/// Production code never links this host-only helper.
pub fn sign_vault_fixture_for_network(
    fixture: &FixtureBuild,
    network: NetworkId,
) -> Result<SignedFixture> {
    sign_for_seed_and_network(fixture, &SYNTHETIC_VAULT_SEED, network)
}

fn sign_for_seed(fixture: &FixtureBuild, seed: &[u8]) -> Result<SignedFixture> {
    sign_for_seed_and_network(fixture, seed, NetworkId::Testnet)
}

fn sign_for_seed_and_network(
    fixture: &FixtureBuild,
    seed: &[u8],
    network: NetworkId,
) -> Result<SignedFixture> {
    let seed_fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(seed)
        .context("derive synthetic ZIP 32 seed fingerprint")?;
    let capabilities = AccountCapabilities::new(
        AccountCapabilities::VERIFY_ORCHARD_RECEIVE | AccountCapabilities::SIGN_IRONWOOD,
    )
    .map_err(|e| anyhow::anyhow!("construct account capabilities: {e}"))?;
    let account_export = AccountExport::new(
        network,
        0,
        SeedFingerprint::new(seed_fingerprint.to_bytes()),
        fixture.account_ufvk.clone(),
        capabilities,
    )
    .map_err(|e| anyhow::anyhow!("construct account export: {e}"))?;
    let request = SigningRequest::new(
        RequestId::new([0x51; 32]),
        network,
        account_export.account_commitment,
        fixture.signer_pczt.clone(),
    )
    .map_err(|e| anyhow::anyhow!("construct signing request: {e}"))?;
    let account = AccountContext::from_ufvk(
        network,
        &fixture.account_ufvk,
        account_export.account_commitment,
    )
    .context("construct non-secret account context")?;
    let validated = validate_signing_request(Policy::nu6_3(network), &request, &account)
        .context("validate signer-view request")?;
    ensure!(
        validated.effect_hash() == &fixture.effect_hash,
        "core and host effect hashes differ"
    );
    let review = validated.review().clone();
    let review_hash = *validated.review_hash();
    let response = vault_core::sign_authorized(validated.authorize_for_test(), seed)
        .context("sign authorized synthetic request")?;
    let finalized = verify_and_finalize(&fixture.proven_pczt, &request, review_hash, &response)
        .context("verify response and extract final transaction")?;

    let account_wire = Message::AccountExport(account_export.clone())
        .encode()
        .map_err(|e| anyhow::anyhow!("encode account export: {e}"))?;
    let request_wire = Message::SigningRequest(request.clone())
        .encode()
        .map_err(|e| anyhow::anyhow!("encode signing request: {e}"))?;
    let response_wire = Message::SigningResponse(response.clone())
        .encode()
        .map_err(|e| anyhow::anyhow!("encode signing response: {e}"))?;

    Ok(SignedFixture {
        account_export,
        request,
        review,
        response,
        finalized,
        account_wire,
        request_wire,
        response_wire,
    })
}
