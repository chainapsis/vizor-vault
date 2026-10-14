//! Reproducible host evidence for the public entropy-zero native vault.

use std::{fs, path::Path, time::Duration};

use anyhow::{Context, Result, ensure};
use seal_core::{
    AccountContext,
    multiple_recipient::{
        MultipleRecipientPolicy, sign_multiple_recipient_authorized,
        validate_multiple_recipient_signing_request,
    },
};
use seal_protocol::{
    AccountCapabilities, AccountExport, Message, NetworkId, ReceiveStatus, RequestId,
    SeedFingerprint, SigningRequest, UrFragmentEncoder, UrReassembler,
};
use serde_json::json;

use crate::{
    finalization::verify_and_finalize,
    fixture::{SYNTHETIC_VAULT_SEED, build_multiple_recipient_vault_fixture_for_seed, sha256},
};

const REQUEST_ID: [u8; 32] = [0x71; 32];
const FRAGMENT_DATA_BYTES: usize = 250;

/// Writes a fresh, public-only fixture and refuses to replace an existing path.
pub fn write_public_native_vault_fixture(destination: &Path) -> Result<()> {
    ensure!(!destination.exists(), "destination already exists");
    let fixture = build_multiple_recipient_vault_fixture_for_seed(
        &SYNTHETIC_VAULT_SEED,
        seal_core::multiple_recipient::MAX_RECIPIENTS,
    )?;
    let seed_fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(&SYNTHETIC_VAULT_SEED)
        .context("derive public vault seed fingerprint")?;
    let capabilities = AccountCapabilities::new(
        AccountCapabilities::VERIFY_ORCHARD_RECEIVE | AccountCapabilities::SIGN_IRONWOOD,
    )
    .map_err(|error| anyhow::anyhow!("construct account capabilities: {error}"))?;
    let account = AccountExport::new(
        NetworkId::Testnet,
        0,
        SeedFingerprint::new(seed_fingerprint.to_bytes()),
        fixture.account_ufvk.clone(),
        capabilities,
    )
    .map_err(|error| anyhow::anyhow!("construct account export: {error}"))?;
    let request = SigningRequest::new(
        RequestId::new(REQUEST_ID),
        NetworkId::Testnet,
        account.account_commitment,
        fixture.signer_pczt.clone(),
    )
    .map_err(|error| anyhow::anyhow!("construct signing request: {error}"))?;
    let context = AccountContext::from_ufvk(
        NetworkId::Testnet,
        &fixture.account_ufvk,
        account.account_commitment,
    )?;
    let validated = validate_multiple_recipient_signing_request(
        MultipleRecipientPolicy::bounded_testnet(),
        &request,
        &context,
    )?;
    ensure!(
        validated.effect_hash() == &fixture.effect_hash,
        "core and original PCZT effect hashes differ"
    );
    let review = validated.review().clone();
    let review_hash = *validated.review_hash();
    let response =
        sign_multiple_recipient_authorized(validated.authorize_for_test(), &SYNTHETIC_VAULT_SEED)?;
    let finalized = verify_and_finalize(&fixture.proven_pczt, &request, review_hash, &response)
        .context("independently apply signatures to original proven PCZT")?;

    let account_wire = Message::AccountExport(account.clone()).encode()?;
    let request_message = Message::SigningRequest(request.clone());
    let request_wire = request_message.encode()?;
    let response_wire = Message::SigningResponse(response.clone()).encode()?;
    let review_wire = serde_json::to_vec_pretty(&review)?;
    let mut encoder = UrFragmentEncoder::new(&request_message, FRAGMENT_DATA_BYTES)?;
    let frames = (0..encoder.fragment_count())
        .map(|_| encoder.next_fragment())
        .collect::<Result<Vec<_>, _>>()?;
    let frame_wire = serde_json::to_vec_pretty(&json!({
        "synthetic": true,
        "message": "SigningRequest",
        "maxFragmentDataBytes": FRAGMENT_DATA_BYTES,
        "cadenceMs": 250,
        "quietZoneModules": 4,
        "moduleScale": 4,
        "frames": frames,
    }))?;

    fs::create_dir(destination)?;
    let artifacts = [
        ("account-export.cbor", account_wire.as_slice()),
        ("request.cbor", request_wire.as_slice()),
        ("response.cbor", response_wire.as_slice()),
        ("review.json", review_wire.as_slice()),
        ("request-frames.json", frame_wire.as_slice()),
        (
            "multiple-recipient-request-frames.json",
            frame_wire.as_slice(),
        ),
        ("base.pczt", fixture.base_pczt.as_slice()),
        ("signer-view.pczt", fixture.signer_pczt.as_slice()),
        ("proven.pczt", fixture.proven_pczt.as_slice()),
        ("final.tx", finalized.bytes.as_slice()),
    ];
    let mut hashes = serde_json::Map::new();
    for (name, bytes) in artifacts {
        fs::write(destination.join(name), bytes)?;
        hashes.insert(
            name.to_owned(),
            json!({"bytes": bytes.len(), "sha256": hex::encode(sha256(bytes))}),
        );
    }
    let manifest = json!({
        "schema": "seal-mobile-multiple-recipient-native-vault-fixture-v2",
        "synthetic_only": true,
        "synthetic_seed_public": true,
        "source": "public BIP39 entropy-zero native vault account",
        "profile": "multiple_recipient_v1",
        "recipient_count": review.recipients.len(),
        "request_id": hex::encode(REQUEST_ID),
        "bindings": {
            "account_commitment": hex::encode(account.account_commitment.as_bytes()),
            "request_digest": hex::encode(request.request_digest.as_bytes()),
            "review_hash": hex::encode(review_hash.as_bytes()),
            "effect_hash": hex::encode(fixture.effect_hash),
            "final_txid": hex::encode(finalized.txid),
        },
        "verification": {
            "signer": "revalidates the exact immutable signer-view PCZT after authorization",
            "host": "applies the detached signature set to the exact original proven.pczt and extracts final.tx",
        },
        "physical_acceptance": "pending",
        "artifacts": hashes,
    });
    fs::write(
        destination.join("manifest.json"),
        serde_json::to_vec_pretty(&manifest)?,
    )?;
    Ok(())
}

/// Independently verifies a captured mobile response against one exact fixture.
pub fn verify_captured_response(fixture_directory: &Path, response_path: &Path) -> Result<()> {
    let Message::AccountExport(account) =
        Message::decode(&fs::read(fixture_directory.join("account-export.cbor"))?)?
    else {
        anyhow::bail!("fixture account export is invalid")
    };
    let Message::SigningRequest(request) =
        Message::decode(&fs::read(fixture_directory.join("request.cbor"))?)?
    else {
        anyhow::bail!("fixture request is invalid")
    };
    let response_bytes = fs::read(response_path)?;
    ensure!(
        response_bytes.len() <= 1536,
        "response exceeds mobile display bound"
    );
    let Message::SigningResponse(response) = Message::decode(&response_bytes)? else {
        anyhow::bail!("captured message is not a signing response")
    };
    let context = AccountContext::from_ufvk(
        account.network,
        &account.canonical_ufvk,
        account.account_commitment,
    )?;
    let validated = validate_multiple_recipient_signing_request(
        MultipleRecipientPolicy::bounded_testnet(),
        &request,
        &context,
    )?;
    let finalized = verify_and_finalize(
        &fs::read(fixture_directory.join("proven.pczt"))?,
        &request,
        *validated.review_hash(),
        &response,
    )?;
    let manifest: serde_json::Value =
        serde_json::from_slice(&fs::read(fixture_directory.join("manifest.json"))?)?;
    ensure!(
        manifest["bindings"]["final_txid"] == hex::encode(finalized.txid),
        "captured response final txid differs from fixture manifest"
    );
    println!(
        "Verified captured multiple-recipient response against original proven PCZT; txid={}",
        hex::encode(finalized.txid)
    );
    Ok(())
}

/// Verifies a captured response against the request QR cycle and the exact
/// proof PCZT persisted by the synthetic companion checkpoint. No review
/// claim or replacement PCZT is accepted; the review is derived again from
/// the public account export and canonical request.
pub fn verify_dynamic_captured_response(
    account_path: &Path,
    request_frames_path: &Path,
    proof_pczt_batch_path: &Path,
    response_path: &Path,
) -> Result<serde_json::Value> {
    let Message::AccountExport(account) = Message::decode(&fs::read(account_path)?)? else {
        anyhow::bail!("captured account export is invalid")
    };
    let frame_report: serde_json::Value = serde_json::from_slice(&fs::read(request_frames_path)?)?;
    let frames = frame_report["frames"]
        .as_array()
        .context("captured request frames are missing")?;
    ensure!(
        (1..=128).contains(&frames.len()),
        "captured request frame count is invalid"
    );
    let mut reassembler = UrReassembler::new();
    let mut request_message = None;
    for (index, frame) in frames.iter().enumerate() {
        let frame = frame
            .as_str()
            .context("captured request frame is invalid")?;
        ensure!(frame.len() <= 4096, "captured request frame is oversized");
        if let ReceiveStatus::Complete(message) = reassembler.receive(frame, Duration::ZERO)? {
            ensure!(
                index + 1 == frames.len(),
                "captured request has trailing frames"
            );
            request_message = Some(message);
        }
    }
    let Some(Message::SigningRequest(request)) = request_message else {
        anyhow::bail!("captured request is incomplete or has the wrong message kind")
    };
    let response_bytes = fs::read(response_path)?;
    ensure!(
        response_bytes.len() <= 1536,
        "response exceeds mobile display bound"
    );
    let Message::SigningResponse(response) = Message::decode(&response_bytes)? else {
        anyhow::bail!("captured message is not a signing response")
    };
    let context = AccountContext::from_ufvk(
        account.network,
        &account.canonical_ufvk,
        account.account_commitment,
    )?;
    let validated = validate_multiple_recipient_signing_request(
        MultipleRecipientPolicy::bounded_testnet(),
        &request,
        &context,
    )?;
    let review = validated.review().clone();
    let batch = fs::read(proof_pczt_batch_path)?;
    ensure!(
        batch.get(..4) == Some(b"VLB1"),
        "captured proof batch is invalid"
    );
    ensure!(batch.len() >= 12, "captured proof batch is truncated");
    let count = u32::from_le_bytes(batch[4..8].try_into().expect("four bytes"));
    let length = u32::from_le_bytes(batch[8..12].try_into().expect("four bytes")) as usize;
    ensure!(
        count == 1 && 12usize.checked_add(length) == Some(batch.len()),
        "multiple-recipient proof batch must contain exactly one PCZT"
    );
    let finalized =
        verify_and_finalize(&batch[12..], &request, *validated.review_hash(), &response)?;
    Ok(json!({
        "schema": "seal.multiple-recipient-captured-response-verification.v1",
        "profile": "multiple_recipient_v1",
        "recipientCount": review.recipients.len(),
        "recipientTotalZat": review.recipient_total_zat,
        "feeZat": review.fee_zat,
        "totalDebitZat": review.total_debit_zat,
        "txid": hex::encode(finalized.txid.iter().rev().copied().collect::<Vec<_>>()),
        "nativeTxid": hex::encode(finalized.txid),
    }))
}
