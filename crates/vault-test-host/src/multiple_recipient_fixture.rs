//! Public host pipeline for the bounded one-transaction/multiple-recipient profile.

use std::{fs, path::Path};

use anyhow::{Context, Result, ensure};
use serde_json::json;
use vault_core::{
    AccountContext,
    multiple_recipient::{
        MultipleRecipientPolicy, MultipleRecipientReview, sign_multiple_recipient_authorized,
        validate_multiple_recipient_signing_request,
    },
};
use vault_protocol::{
    AccountCapabilities, AccountExport, Message, NetworkId, RequestId, SeedFingerprint,
    SigningRequest, SigningResponse,
};

use crate::{
    finalization::{FinalizedTransaction, verify_and_finalize},
    fixture::{
        MULTIPLE_RECIPIENT_CHANGE_VALUE, MULTIPLE_RECIPIENT_FEE_VALUE, MULTIPLE_RECIPIENT_VALUES,
        MultipleRecipientFixtureBuild, SYNTHETIC_SENDER_SEED,
        build_multiple_recipient_fixture_for_seed_and_network, sha256,
    },
};

pub struct SignedMultipleRecipientFixture {
    pub fixture: MultipleRecipientFixtureBuild,
    pub account_export: AccountExport,
    pub request: SigningRequest,
    pub review: MultipleRecipientReview,
    pub response: SigningResponse,
    pub finalized: FinalizedTransaction,
    pub account_wire: Vec<u8>,
    pub request_wire: Vec<u8>,
    pub response_wire: Vec<u8>,
}

pub fn sign_multiple_recipient_fixture() -> Result<SignedMultipleRecipientFixture> {
    sign_multiple_recipient_fixture_for_count(vault_core::multiple_recipient::MAX_RECIPIENTS)
}

/// Runs the full synthetic host and signer pipeline for a supported count.
pub fn sign_multiple_recipient_fixture_for_count(
    recipient_count: usize,
) -> Result<SignedMultipleRecipientFixture> {
    sign_multiple_recipient_fixture_for_network(NetworkId::Testnet, recipient_count)
}

pub fn sign_multiple_recipient_fixture_for_network(
    network: NetworkId,
    recipient_count: usize,
) -> Result<SignedMultipleRecipientFixture> {
    let seed = &SYNTHETIC_SENDER_SEED;
    let fixture = build_multiple_recipient_fixture_for_seed_and_network(
        seed,
        recipient_count,
        false,
        network,
    )?;
    let seed_fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(seed)
        .context("derive synthetic ZIP 32 seed fingerprint")?;
    let capabilities = AccountCapabilities::new(
        AccountCapabilities::VERIFY_ORCHARD_RECEIVE | AccountCapabilities::SIGN_IRONWOOD,
    )
    .map_err(|error| anyhow::anyhow!("construct account capabilities: {error}"))?;
    let account_export = AccountExport::new(
        network,
        0,
        SeedFingerprint::new(seed_fingerprint.to_bytes()),
        fixture.account_ufvk.clone(),
        capabilities,
    )
    .map_err(|error| anyhow::anyhow!("construct account export: {error}"))?;
    let request = SigningRequest::new(
        RequestId::new([0x71; 32]),
        network,
        account_export.account_commitment,
        fixture.signer_pczt.clone(),
    )
    .map_err(|error| anyhow::anyhow!("construct signing request: {error}"))?;
    let account = AccountContext::from_ufvk(
        network,
        &fixture.account_ufvk,
        account_export.account_commitment,
    )
    .context("construct non-secret account context")?;
    let validated = validate_multiple_recipient_signing_request(
        MultipleRecipientPolicy::bounded(network),
        &request,
        &account,
    )
    .context("validate multiple-recipient signer view")?;
    ensure!(
        validated.effect_hash() == &fixture.effect_hash,
        "core and host effect hashes differ"
    );
    let review = validated.review().clone();
    let review_hash = *validated.review_hash();
    let response = sign_multiple_recipient_authorized(validated.authorize_for_test(), seed)
        .context("sign authorized multiple-recipient request")?;
    let finalized = verify_and_finalize(&fixture.proven_pczt, &request, review_hash, &response)
        .context("verify signatures against original PCZT and extract transaction")?;
    let account_wire = Message::AccountExport(account_export.clone())
        .encode()
        .map_err(|error| anyhow::anyhow!("encode account export: {error}"))?;
    let request_wire = Message::SigningRequest(request.clone())
        .encode()
        .map_err(|error| anyhow::anyhow!("encode signing request: {error}"))?;
    let response_wire = Message::SigningResponse(response.clone())
        .encode()
        .map_err(|error| anyhow::anyhow!("encode signing response: {error}"))?;
    Ok(SignedMultipleRecipientFixture {
        fixture,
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

/// Writes the public maximum-capacity software vector for independent host use.
///
/// This vector is synthetic tooling evidence. It does not enable the profile in
/// either mobile application, and it is not physical QR performance evidence.
pub fn write_public_vectors(destination: &Path) -> Result<()> {
    let signed = sign_multiple_recipient_fixture()?;
    let artifacts = [
        ("account-export.cbor", signed.account_wire.as_slice()),
        ("request.cbor", signed.request_wire.as_slice()),
        ("response.cbor", signed.response_wire.as_slice()),
        ("base.pczt", signed.fixture.base_pczt.as_slice()),
        ("signer-view.pczt", signed.fixture.signer_pczt.as_slice()),
        ("proven.pczt", signed.fixture.proven_pczt.as_slice()),
        ("final.tx", signed.finalized.bytes.as_slice()),
    ];
    fs::create_dir_all(destination)?;
    let mut artifact_manifest = serde_json::Map::new();
    for (name, bytes) in artifacts {
        artifact_manifest.insert(
            name.to_owned(),
            json!({
                "bytes": bytes.len(),
                "sha256": hex::encode(sha256(bytes)),
            }),
        );
        fs::write(destination.join(name), bytes)?;
    }

    let review_bytes = serde_json::to_vec_pretty(&signed.review)?;
    artifact_manifest.insert(
        "review.json".to_owned(),
        json!({
            "bytes": review_bytes.len(),
            "sha256": hex::encode(sha256(&review_bytes)),
        }),
    );
    fs::write(destination.join("review.json"), review_bytes)?;

    let addresses_bytes = serde_json::to_vec_pretty(&json!({
        "recipients": signed.fixture.recipient_addresses,
        "change": signed.fixture.change_address,
    }))?;
    artifact_manifest.insert(
        "addresses.json".to_owned(),
        json!({
            "bytes": addresses_bytes.len(),
            "sha256": hex::encode(sha256(&addresses_bytes)),
        }),
    );
    fs::write(destination.join("addresses.json"), addresses_bytes)?;

    let manifest = json!({
        "schema": "seal-multiple-recipient-host-vector-v1",
        "synthetic_only": true,
        "synthetic_seed_public": true,
        "synthetic_sender_seed_hex": hex::encode(SYNTHETIC_SENDER_SEED),
        "activation": {
            "signer_mobile": "closed",
            "companion_mobile": "closed",
        },
        "profile": {
            "network": "testnet",
            "account_index": 0,
            "transaction_version": signed.review.transaction_version,
            "consensus_branch_id": signed.review.consensus_branch_id,
            "pool": "ironwood",
            "minimum_recipients": vault_core::multiple_recipient::MIN_RECIPIENTS,
            "maximum_recipients": vault_core::multiple_recipient::MAX_RECIPIENTS,
            "maximum_actions": vault_core::multiple_recipient::MAX_RECIPIENTS + 1,
            "maximum_pczt_bytes": vault_core::MAX_PCZT_BYTES,
            "physical_qr_measurement": "pending",
            "cap_basis": "maximum-capacity public software fixture within the existing 64 KiB PCZT serialization bound",
            "software_cap_evidence": {
                "fixture_recipients": signed.review.recipients.len(),
                "fixture_actions": signed.review.action_count,
                "signer_pczt_bytes": signed.fixture.signer_pczt.len(),
                "serialization_headroom_bytes": vault_core::MAX_PCZT_BYTES - signed.fixture.signer_pczt.len(),
            },
        },
        "fixture": {
            "recipient_values_zat": MULTIPLE_RECIPIENT_VALUES,
            "change_value_zat": MULTIPLE_RECIPIENT_CHANGE_VALUE,
            "fee_zat": MULTIPLE_RECIPIENT_FEE_VALUE,
            "recipient_total_zat": signed.review.recipient_total_zat,
            "total_debit_zat": signed.review.total_debit_zat,
            "action_count": signed.review.action_count,
            "required_signatures": signed.response.signatures.len(),
            "expiry_height": signed.review.expiry_height,
        },
        "bindings": {
            "account_commitment": hex::encode(signed.account_export.account_commitment.as_bytes()),
            "request_digest": hex::encode(signed.request.request_digest.as_bytes()),
            "review_hash": hex::encode(signed.response.review_hash.as_bytes()),
            "effect_hash": hex::encode(signed.fixture.effect_hash),
            "final_txid": hex::encode(signed.finalized.txid),
        },
        "verification": {
            "signer": "reparses and revalidates the exact immutable signer-view PCZT after authorization",
            "host": "applies the detached response only after exact binding and signature-set checks against proven.pczt",
        },
        "artifacts": artifact_manifest,
    });
    fs::write(
        destination.join("manifest.json"),
        serde_json::to_vec_pretty(&manifest)?,
    )?;
    Ok(())
}
