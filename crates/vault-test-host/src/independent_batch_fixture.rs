//! Public host pipeline for a closed independent-transaction batch profile.
//!
//! Each item remains an ordinary transaction. This module proves only the
//! protocol and host composition; it does not grant signer or app authority.

use std::{collections::HashSet, fs, path::Path};

use anyhow::{Context, Result, ensure};
use serde_json::json;
use thiserror::Error;
use vault_core::{
    AccountContext, Policy, Review,
    independent_batch::{
        IndependentBatchPolicy, sign_independent_batch_authorized,
        validate_independent_batch_request,
    },
    signing_account::SigningAccountContext,
    validate_signing_request,
};
use vault_protocol::{
    AccountExport, BatchId, EffectHash, IndependentBatchRequest, IndependentBatchRequestItem,
    IndependentBatchResponse, Message, NetworkId, RequestId, SeedFingerprint, SigningRequest,
    encode_ur_fragments,
};

use crate::{
    finalization::{FinalizedTransaction, verify_and_finalize},
    fixture::{
        FEE_VALUE, FixtureBuild, INDEPENDENT_BATCH_EXTERNAL_VALUES, SYNTHETIC_SENDER_SEED,
        build_independent_batch_item_for_seed_and_network, mutate_expiry_height,
        resign_dummy_action, sha256,
    },
};

pub const PUBLIC_BATCH_ITEMS: usize = 3;

pub struct SignedIndependentBatchFixture {
    pub fixtures: Vec<FixtureBuild>,
    pub account_export: AccountExport,
    pub reviews: Vec<Review>,
    pub request: IndependentBatchRequest,
    pub response: IndependentBatchResponse,
    pub finalized: Vec<FinalizedTransaction>,
    pub account_wire: Vec<u8>,
    pub request_wire: Vec<u8>,
    pub response_wire: Vec<u8>,
}

#[derive(Debug, Error, PartialEq, Eq)]
pub enum BatchHostVerificationError {
    #[error("batch response does not bind to the complete original request")]
    ProtocolBinding,
    #[error("batch host item count differs from the request")]
    ItemCount,
    #[error("batch item {0} does not match its independently derived review")]
    ItemBinding(usize),
    #[error("batch items contain a conflicting spend")]
    ConflictingSpend,
    #[error("batch item {0} failed ordinary validation: {1}")]
    OrdinaryValidation(usize, String),
    #[error("batch item {0} failed original-PCZT verification: {1}")]
    Finalization(usize, String),
}

pub fn sign_independent_batch_fixture() -> Result<SignedIndependentBatchFixture> {
    sign_independent_batch_fixture_for_seed(&SYNTHETIC_SENDER_SEED, true)
}

pub fn sign_independent_batch_fixture_for_seed(
    seed: &[u8],
    native_vault: bool,
) -> Result<SignedIndependentBatchFixture> {
    sign_independent_batch_fixture_for_seed_and_network(seed, native_vault, NetworkId::Testnet)
}

pub fn sign_independent_batch_fixture_for_seed_and_network(
    seed: &[u8],
    native_vault: bool,
    network: NetworkId,
) -> Result<SignedIndependentBatchFixture> {
    let fixtures = (0..PUBLIC_BATCH_ITEMS)
        .map(|ordinal| {
            build_independent_batch_item_for_seed_and_network(seed, ordinal, native_vault, network)
        })
        .collect::<Result<Vec<_>>>()?;
    ensure!(
        fixtures
            .iter()
            .all(|fixture| fixture.account_ufvk == fixtures[0].account_ufvk),
        "independent batch fixtures must use one account"
    );
    let account_export = account_export_for_seed(&fixtures[0].account_ufvk, seed, network)?;
    let signing_account = SigningAccountContext::from_account_export(&account_export)
        .context("construct independent batch signing account context")?;
    let account = signing_account.account_context();

    let mut request_items = Vec::with_capacity(fixtures.len());
    let mut reviews = Vec::with_capacity(fixtures.len());
    for (index, fixture) in fixtures.iter().enumerate() {
        let request = SigningRequest::new(
            RequestId::new([0xb0 + index as u8; 32]),
            network,
            account_export.account_commitment,
            fixture.signer_pczt.clone(),
        )
        .map_err(|error| anyhow::anyhow!("construct batch item request: {error}"))?;
        let validated = validate_signing_request(Policy::nu6_3(network), &request, &account)
            .context("validate independent ordinary item")?;
        ensure!(
            validated.effect_hash() == &fixture.effect_hash,
            "core and host item effect hashes differ"
        );
        let review = validated.review().clone();
        let request_item = IndependentBatchRequestItem::new(
            index as u32,
            request.request_id,
            request.network,
            request.account_commitment,
            request.pczt().to_vec(),
            *validated.review_hash(),
            EffectHash::new(*validated.effect_hash()),
            review.external.amount_zat,
            review.fee_zat,
            review.external.amount_zat + review.fee_zat,
        )
        .map_err(|error| anyhow::anyhow!("construct batch request item: {error}"))?;
        request_items.push(request_item);
        reviews.push(review);
    }

    let request = IndependentBatchRequest::new(
        BatchId::new([0xa1; 32]),
        network,
        account_export.account_commitment,
        request_items,
    )
    .map_err(|error| anyhow::anyhow!("construct independent batch request: {error}"))?;
    let validated = validate_independent_batch_request(
        IndependentBatchPolicy::bounded(network),
        &request,
        &signing_account,
    )
    .map_err(|error| anyhow::anyhow!("validate independent batch authority: {error}"))?;
    ensure!(
        validated
            .review()
            .items
            .iter()
            .map(|item| &item.review)
            .eq(reviews.iter()),
        "batch authority and independent ordinary reviews differ"
    );
    let response = sign_independent_batch_authorized(validated.authorize_for_test(), seed)
        .map_err(|error| anyhow::anyhow!("sign independent batch authority: {error}"))?;
    let originals = fixtures
        .iter()
        .map(|fixture| fixture.proven_pczt.as_slice())
        .collect::<Vec<_>>();
    let finalized = verify_and_finalize_independent_batch(
        &originals,
        &request,
        &response,
        &fixtures[0].account_ufvk,
    )
    .map_err(|error| anyhow::anyhow!("verify independent batch: {error}"))?;

    let account_wire = Message::AccountExport(account_export.clone())
        .encode()
        .map_err(|error| anyhow::anyhow!("encode account export: {error}"))?;
    let request_wire = Message::IndependentBatchRequest(request.clone())
        .encode()
        .map_err(|error| anyhow::anyhow!("encode batch request: {error}"))?;
    let response_wire = Message::IndependentBatchResponse(response.clone())
        .encode()
        .map_err(|error| anyhow::anyhow!("encode batch response: {error}"))?;
    Ok(SignedIndependentBatchFixture {
        fixtures,
        account_export,
        reviews,
        request,
        response,
        finalized,
        account_wire,
        request_wire,
        response_wire,
    })
}

pub fn verify_and_finalize_independent_batch(
    original_pczts: &[&[u8]],
    request: &IndependentBatchRequest,
    response: &IndependentBatchResponse,
    canonical_ufvk: &str,
) -> std::result::Result<Vec<FinalizedTransaction>, BatchHostVerificationError> {
    response
        .verify_binding(request)
        .map_err(|_| BatchHostVerificationError::ProtocolBinding)?;
    if original_pczts.len() != request.items.len() {
        return Err(BatchHostVerificationError::ItemCount);
    }
    let account =
        AccountContext::from_ufvk(request.network, canonical_ufvk, request.account_commitment)
            .map_err(|error| {
                BatchHostVerificationError::OrdinaryValidation(0, error.to_string())
            })?;
    let mut requests = Vec::with_capacity(request.items.len());
    let mut nullifiers = HashSet::new();
    for (index, item) in request.items.iter().enumerate() {
        let ordinary = SigningRequest::new(
            item.request_id,
            request.network,
            request.account_commitment,
            item.pczt().to_vec(),
        )
        .map_err(|error| {
            BatchHostVerificationError::OrdinaryValidation(index, error.to_string())
        })?;
        let validated =
            validate_signing_request(Policy::nu6_3(request.network), &ordinary, &account).map_err(
                |error| BatchHostVerificationError::OrdinaryValidation(index, error.to_string()),
            )?;
        let review = validated.review();
        if ordinary.request_digest != item.request_digest
            || validated.review_hash() != &item.review_hash
            || validated.effect_hash() != item.effect_hash.as_bytes()
            || review.external.amount_zat != item.recipient_zat
            || review.fee_zat != item.fee_zat
            || review.external.amount_zat.checked_add(review.fee_zat) != Some(item.total_debit_zat)
        {
            return Err(BatchHostVerificationError::ItemBinding(index));
        }
        for input in &review.inputs {
            if !nullifiers.insert(input.nullifier) {
                return Err(BatchHostVerificationError::ConflictingSpend);
            }
        }
        requests.push(ordinary);
    }

    let mut finalized = Vec::with_capacity(request.items.len());
    for (index, ((original, ordinary), response_item)) in original_pczts
        .iter()
        .zip(&requests)
        .zip(&response.items)
        .enumerate()
    {
        finalized.push(
            verify_and_finalize(
                original,
                ordinary,
                request.items[index].review_hash,
                &response_item.response,
            )
            .map_err(|error| BatchHostVerificationError::Finalization(index, error.to_string()))?,
        );
    }
    Ok(finalized)
}

pub fn build_conflicting_batch_request() -> Result<(AccountExport, IndependentBatchRequest)> {
    let fixture = build_independent_batch_item_for_seed_and_network(
        &SYNTHETIC_SENDER_SEED,
        0,
        true,
        NetworkId::Testnet,
    )?;
    let account_export = account_export(&fixture.account_ufvk)?;
    let account = AccountContext::from_ufvk(
        NetworkId::Testnet,
        &fixture.account_ufvk,
        account_export.account_commitment,
    )?;
    let real_action_index = usize::try_from(fixture.expected_signing_actions[0].action_index)
        .context("conflicting fixture action index")?;
    let dummy_action_index = (0..2)
        .find(|index| *index != real_action_index)
        .context("conflicting fixture dummy action")?;
    let conflicting_pczt = resign_dummy_action(
        &mutate_expiry_height(&fixture.signer_pczt, fixture.target_height + 1)?,
        dummy_action_index,
        fixture.dummy_spending_key,
    )?;
    let pczts = [fixture.signer_pczt, conflicting_pczt];
    let mut items = Vec::with_capacity(2);
    for (index, pczt) in pczts.into_iter().enumerate() {
        let ordinary = SigningRequest::new(
            RequestId::new([0xd0 + index as u8; 32]),
            NetworkId::Testnet,
            account_export.account_commitment,
            pczt,
        )
        .map_err(|error| anyhow::anyhow!("construct conflicting request: {error}"))?;
        let validated =
            validate_signing_request(Policy::nu6_3(NetworkId::Testnet), &ordinary, &account)?;
        let review = validated.review();
        items.push(
            IndependentBatchRequestItem::new(
                index as u32,
                ordinary.request_id,
                ordinary.network,
                ordinary.account_commitment,
                ordinary.pczt().to_vec(),
                *validated.review_hash(),
                EffectHash::new(*validated.effect_hash()),
                review.external.amount_zat,
                review.fee_zat,
                review.external.amount_zat + review.fee_zat,
            )
            .map_err(|error| anyhow::anyhow!("construct conflicting batch item: {error}"))?,
        );
    }
    let request = IndependentBatchRequest::new(
        BatchId::new([0xcf; 32]),
        NetworkId::Testnet,
        account_export.account_commitment,
        items,
    )
    .map_err(|error| anyhow::anyhow!("construct conflicting batch: {error}"))?;
    Ok((account_export, request))
}

fn account_export(canonical_ufvk: &str) -> Result<AccountExport> {
    account_export_for_seed(canonical_ufvk, &SYNTHETIC_SENDER_SEED, NetworkId::Testnet)
}

fn account_export_for_seed(
    canonical_ufvk: &str,
    seed: &[u8],
    network: NetworkId,
) -> Result<AccountExport> {
    let seed_fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(seed)
        .context("derive synthetic ZIP 32 seed fingerprint")?;
    AccountExport::new(
        network,
        0,
        SeedFingerprint::new(seed_fingerprint.to_bytes()),
        canonical_ufvk.to_owned(),
    )
    .map_err(|error| anyhow::anyhow!("construct account export: {error}"))
}

pub fn write_public_vectors(destination: &Path) -> Result<()> {
    let signed = sign_independent_batch_fixture()?;
    let request_fragments =
        encode_ur_fragments(&Message::IndependentBatchRequest(signed.request.clone()))
            .map_err(|error| anyhow::anyhow!("fragment batch request: {error}"))?;
    let response_fragments =
        encode_ur_fragments(&Message::IndependentBatchResponse(signed.response.clone()))
            .map_err(|error| anyhow::anyhow!("fragment batch response: {error}"))?;
    fs::create_dir_all(destination)?;
    fs::create_dir_all(destination.join("negative"))?;
    let mut artifact_manifest = serde_json::Map::new();
    let mut write_artifact = |name: &str, bytes: &[u8]| -> Result<()> {
        artifact_manifest.insert(
            name.to_owned(),
            json!({"bytes": bytes.len(), "sha256": hex::encode(sha256(bytes))}),
        );
        fs::write(destination.join(name), bytes)?;
        Ok(())
    };
    write_artifact("account-export.cbor", &signed.account_wire)?;
    write_artifact("request.cbor", &signed.request_wire)?;
    write_artifact("response.cbor", &signed.response_wire)?;
    for (index, ((fixture, review), finalized)) in signed
        .fixtures
        .iter()
        .zip(&signed.reviews)
        .zip(&signed.finalized)
        .enumerate()
    {
        write_artifact(&format!("item-{index}-base.pczt"), &fixture.base_pczt)?;
        write_artifact(&format!("item-{index}-signer.pczt"), &fixture.signer_pczt)?;
        write_artifact(&format!("item-{index}-proven.pczt"), &fixture.proven_pczt)?;
        write_artifact(&format!("item-{index}-final.tx"), &finalized.bytes)?;
        write_artifact(
            &format!("item-{index}-review.json"),
            &serde_json::to_vec_pretty(review)?,
        )?;
    }

    let (_, conflicting) = build_conflicting_batch_request()?;
    let conflicting_wire = Message::IndependentBatchRequest(conflicting.clone())
        .encode()
        .map_err(|error| anyhow::anyhow!("encode conflicting request: {error}"))?;
    write_artifact("negative/conflicting-input-request.cbor", &conflicting_wire)?;
    let conflicting_descriptor = serde_json::to_vec_pretty(&json!({
        "schema": "seal-independent-batch-negative-v1",
        "name": "conflicting-input",
        "expected_host_error": "ConflictingSpend",
        "transport_result": "canonical request; protocol metadata cannot inspect nullifiers",
        "authority_result": "host/native batch authority must derive and reject the shared nullifier"
    }))?;
    write_artifact("negative/conflicting-input.json", &conflicting_descriptor)?;

    let partial = IndependentBatchResponse {
        items: signed.response.items[..2].to_vec(),
        ..signed.response.clone()
    };
    let partial_wire = Message::IndependentBatchResponse(partial)
        .encode()
        .map_err(|error| anyhow::anyhow!("encode partial response: {error}"))?;
    write_artifact("negative/partial-response.cbor", &partial_wire)?;
    let partial_descriptor = serde_json::to_vec_pretty(&json!({
        "schema": "seal-independent-batch-negative-v1",
        "name": "partial-response",
        "expected_protocol_error": "BatchResponseItemCount",
        "authority_result": "the companion must reject the incomplete set without finalizing or submitting any item"
    }))?;
    write_artifact("negative/partial-response.json", &partial_descriptor)?;

    let mut foreign = signed.response.clone();
    foreign.items[2].effect_hash.0[0] ^= 1;
    let foreign_wire = Message::IndependentBatchResponse(foreign)
        .encode()
        .map_err(|error| anyhow::anyhow!("encode foreign response: {error}"))?;
    write_artifact("negative/foreign-item-response.cbor", &foreign_wire)?;
    let foreign_descriptor = serde_json::to_vec_pretty(&json!({
        "schema": "seal-independent-batch-negative-v1",
        "name": "foreign-item-response",
        "expected_protocol_error": "BatchItemBindingMismatch",
        "authority_result": "the companion must reject the foreign item binding without finalizing or submitting any item"
    }))?;
    write_artifact("negative/foreign-item-response.json", &foreign_descriptor)?;

    let manifest = serde_json::to_vec_pretty(&json!({
        "schema": "seal-independent-transaction-batch-host-vector-v1",
        "profile": "independent_transaction_batch_v1",
        "synthetic_only": true,
        "synthetic_seed_public": true,
        "activation": {"signer_mobile": "closed", "companion_mobile": "closed"},
        "transport": {
            "request_ur_type": vault_protocol::UrMessageType::BatchRequest.as_str(),
            "response_ur_type": vault_protocol::UrMessageType::BatchResponse.as_str(),
            "software_item_cap": 4,
            "fixture_items": PUBLIC_BATCH_ITEMS,
            "aggregate_pczt_cap_bytes": vault_protocol::MAX_INDEPENDENT_BATCH_PCZT_BYTES,
            "envelope_cap_bytes": vault_protocol::MAX_ENVELOPE_BYTES,
            "request_default_fragment_count": request_fragments.len(),
            "response_default_fragment_count": response_fragments.len(),
            "physical_qr_measurement": "pending"
        },
        "bindings": {
            "account_commitment": hex::encode(signed.request.account_commitment.as_bytes()),
            "batch_digest": hex::encode(signed.request.batch_digest.as_bytes()),
            "request_digests": signed.request.items.iter().map(|item| hex::encode(item.request_digest.as_bytes())).collect::<Vec<_>>(),
            "review_hashes": signed.request.items.iter().map(|item| hex::encode(item.review_hash.as_bytes())).collect::<Vec<_>>(),
            "effect_hashes": signed.request.items.iter().map(|item| hex::encode(item.effect_hash.as_bytes())).collect::<Vec<_>>()
        },
        "amounts_zat": {
            "recipients": INDEPENDENT_BATCH_EXTERNAL_VALUES,
            "fee_each": FEE_VALUE,
            "recipient_total": signed.request.total_recipient_zat,
            "fee_total": signed.request.total_fee_zat,
            "debit_total": signed.request.total_debit_zat
        },
        "host_verification": {
            "distinct_real_inputs": "three independently built owned notes with distinct derived nullifiers",
            "all_or_nothing": "the complete response set and all ordinary item reviews are checked before any finalized transaction vector is returned",
            "submission_atomicity": "not claimed; broadcast outcomes remain independent",
            "conflicting_spends": "derived nullifiers must be unique across items"
        },
        "artifacts": artifact_manifest
    }))?;
    fs::write(destination.join("manifest.json"), manifest)?;
    Ok(())
}
