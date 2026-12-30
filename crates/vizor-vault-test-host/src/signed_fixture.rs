//! End-to-end synthetic signing fixture across protocol, signer core, and host.

use crate::{
    finalization::{FinalizedTransaction, verify_and_finalize},
    fixture::FixtureBuild,
    round_fixture::{limits, single_request},
};
use anyhow::{Context, Result, ensure};
use vizor_vault_core::{spend::SpendPolicy, spend::SpendReview};
use vizor_vault_protocol::{
    AccountExport, Message, NetworkId, RequestId, SigningRequest, SigningResponse,
};
use vizor_vault_store::native_vault::VaultDraft;

pub struct SignedFixture {
    pub account_export: AccountExport,
    pub request: SigningRequest,
    pub review: SpendReview,
    pub response: SigningResponse,
    pub finalized: FinalizedTransaction,
    pub account_wire: zeroize::Zeroizing<Vec<u8>>,
    pub request_wire: Vec<u8>,
    pub response_wire: Vec<u8>,
}

pub fn sign_vault_fixture(fixture: &FixtureBuild) -> Result<SignedFixture> {
    sign_vault_fixture_for_network(fixture, NetworkId::Testnet)
}

pub fn sign_vault_fixture_for_network(
    fixture: &FixtureBuild,
    network: NetworkId,
) -> Result<SignedFixture> {
    // Published entropy-zero BIP39 test vector, with no funds.
    let mut words = [0u16; 24];
    words[23] = 102;
    let material = VaultDraft::restore_for_network(&words, network)
        .map_err(|e| anyhow::anyhow!("{e:?}"))?
        .complete_restore()
        .map_err(|e| anyhow::anyhow!("{e:?}"))?;
    let account_export = material
        .account_export()
        .map_err(|e| anyhow::anyhow!("{e:?}"))?;
    ensure!(
        fixture.account_ufvk == account_export.canonical_ufvk,
        "fixture account differs"
    );
    let request = SigningRequest::new(
        RequestId::new([0x51; 32]),
        network,
        account_export.account_commitment,
        fixture.signer_pczt.clone(),
    )?;
    let round = single_request(request.clone())?;
    let identity = material
        .process_viewing_identity()
        .map_err(|e| anyhow::anyhow!("{e:?}"))?;
    let prepared = identity
        .prepare_signing_request(SpendPolicy::provisional(network), round.clone(), limits())
        .map_err(|e| anyhow::anyhow!("{e:?}"))?;
    let (_, review, review_hash) = prepared
        .member_reviews_with_hashes()
        .next()
        .context("member review")?;
    let review = review.payment().context("payment")?.clone();
    ensure!(
        review.effect_hash == fixture.effect_hash,
        "core and host effects differ"
    );
    let binding = prepared.review().binding();
    let operation = prepared
        .approve(binding)
        .map_err(|e| anyhow::anyhow!("{e:?}"))?;
    let lease = *operation.lease_bytes();
    let completed = material
        .finish_signing_round(operation, &lease)
        .map_err(|e| anyhow::anyhow!("{e:?}"))?;
    let response = SigningResponse::new(
        request.request_id,
        request.account_commitment,
        request.request_digest,
        review_hash,
        completed.response().children()[0].signatures().to_vec(),
    )?;
    let finalized = verify_and_finalize(&fixture.proven_pczt, &request, review_hash, &response)?;
    let account_wire = Message::AccountExport(account_export.clone()).encode_zeroizing()?;
    let request_wire = round.encode()?;
    let response_wire = completed.canonical_response().to_vec();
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
