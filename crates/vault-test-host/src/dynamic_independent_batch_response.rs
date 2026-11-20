//! Dynamic host verification for a captured independent-transaction batch.

use std::{collections::BTreeSet, fs::File, io::Read, path::Path, time::Duration};

use anyhow::{Context, Result, ensure};
use pczt::{Pczt, roles::redactor::Redactor};
use serde_json::json;
use vault_core::{
    Policy,
    independent_batch::{IndependentBatchPolicy, validate_independent_batch_request},
    signing_account::SigningAccountContext,
    validate_signing_request,
};
use vault_protocol::{Message, NetworkId, ReceiveStatus, SigningRequest, UrReassembler};

use crate::{
    fixture::txid_from_io_finalized_pczt,
    native_vault_multiple_recipient_fixture::verify_dynamic_checkpoint, read_captured_response,
};

const PROFILE: &str = "independent_transaction_batch_v1";
const ITEM_COUNT: usize = 3;
const MAX_PCZT_BATCH_BYTES: usize = 3 * (vault_protocol::MAX_PCZT_BYTES + 4) + 8;
const MAX_ACCOUNT_EXPORT_BYTES: usize = 4 * 1024;
const MAX_REQUEST_ENVELOPE_BYTES: usize = 96 * 1024;
const VIZOR_OWNER_KEY: &str = "vizor:send-lock-owner-v1";

pub fn verify_dynamic_captured_independent_batch_response(
    account_path: &Path,
    request_frames_path: &Path,
    original_pczt_batch_path: &Path,
    proof_pczt_batch_path: &Path,
    signature_pczt_batch_path: &Path,
    response_path: &Path,
) -> Result<serde_json::Value> {
    let account_bytes = read_bounded(account_path, MAX_ACCOUNT_EXPORT_BYTES, "account export")?;
    let Message::AccountExport(account) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::Account.as_str(),
        &account_bytes,
    )?
    else {
        anyhow::bail!("captured account export is invalid")
    };
    let request_bytes = read_bounded(
        request_frames_path,
        MAX_REQUEST_ENVELOPE_BYTES,
        "request envelope",
    )?;
    let envelope: serde_json::Value = serde_json::from_slice(&request_bytes)?;
    let object = envelope
        .as_object()
        .context("captured request envelope is invalid")?;
    let expected = BTreeSet::from(["frames", "namespace", "profile", "schema", "syntheticOnly"]);
    ensure!(
        object.keys().map(String::as_str).collect::<BTreeSet<_>>() == expected,
        "captured request envelope fields are invalid"
    );
    ensure!(
        envelope["schema"] == "vizor.offline-independent-batch-request.v1"
            && envelope["syntheticOnly"] == true
            && envelope["profile"] == PROFILE,
        "captured request envelope binding is invalid"
    );
    let namespace = envelope["namespace"]
        .as_str()
        .context("captured request namespace is invalid")?;
    ensure!(
        namespace.len() == 16
            && namespace
                .bytes()
                .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte)),
        "captured request namespace is invalid"
    );
    let frames = envelope["frames"]
        .as_array()
        .context("captured request frames are missing")?;
    ensure!(
        (1..=128).contains(&frames.len()),
        "captured request frame count is invalid"
    );
    let mut reassembler = UrReassembler::new_for(vault_protocol::UrMessageType::BatchRequest);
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
    let Some(Message::IndependentBatchRequest(request)) = request_message else {
        anyhow::bail!("captured request is incomplete or has the wrong message kind")
    };
    ensure!(
        request.items.len() == ITEM_COUNT,
        "independent batch must contain exactly three items"
    );

    let response_bytes = read_captured_response(response_path)?;
    let Message::IndependentBatchResponse(response) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::BatchResponse.as_str(),
        &response_bytes,
    )?
    else {
        anyhow::bail!("captured message is not an independent batch response")
    };
    response.verify_binding(&request)?;
    let context = SigningAccountContext::from_account_export(&account)?;
    let validated = validate_independent_batch_request(
        IndependentBatchPolicy::bounded(NetworkId::Testnet),
        &request,
        &context,
    )?;
    let parent_review_hash = *validated.review_hash();
    let original_batch = read_bounded(
        original_pczt_batch_path,
        MAX_PCZT_BATCH_BYTES,
        "original batch",
    )?;
    let originals = decode_pczt_batch(&original_batch, ITEM_COUNT, "original")?;
    for (index, (original, item)) in originals.iter().zip(&request.items).enumerate() {
        let pczt = Pczt::parse(original).map_err(|error| {
            anyhow::anyhow!("durable original item {index} is invalid: {error:?}")
        })?;
        let effect = txid_from_io_finalized_pczt(pczt.clone()).map_err(|error| {
            anyhow::anyhow!("durable original item {index} effect is invalid: {error}")
        })?;
        ensure!(
            effect.as_ref() == item.effect_hash.as_bytes(),
            "durable original item {index} effect differs from request"
        );
        let compact = compact_signer_view(pczt)
            .with_context(|| format!("derive durable original item {index} signer view"))?;
        ensure!(
            compact == item.pczt(),
            "durable original item {index} does not reproduce the immutable request"
        );
    }
    let proof_batch = read_bounded(
        proof_pczt_batch_path,
        MAX_PCZT_BATCH_BYTES,
        "proof PCZT batch",
    )?;
    let signature_batch = read_bounded(
        signature_pczt_batch_path,
        MAX_PCZT_BATCH_BYTES,
        "signature PCZT batch",
    )?;
    let proofs = decode_pczt_batch(&proof_batch, ITEM_COUNT, "proof")?;
    let signatures = decode_pczt_batch(&signature_batch, ITEM_COUNT, "signature")?;
    let mut finalized = Vec::with_capacity(ITEM_COUNT);
    for (index, (((item, response_item), proof), signature)) in request
        .items
        .iter()
        .zip(&response.items)
        .zip(&proofs)
        .zip(&signatures)
        .enumerate()
    {
        let ordinary = SigningRequest::new(
            item.request_id,
            request.network,
            request.account_commitment,
            item.pczt().to_vec(),
        )
        .with_context(|| format!("rebuild immutable batch item {index}"))?;
        let ordinary_validated = validate_signing_request(
            Policy::nu6_3(request.network),
            &ordinary,
            context.account_context(),
        )
        .with_context(|| format!("validate immutable batch item {index}"))?;
        ensure!(
            ordinary.request_digest == item.request_digest
                && ordinary_validated.review_hash() == &item.review_hash
                && ordinary_validated.effect_hash() == item.effect_hash.as_bytes(),
            "immutable batch item {index} differs from its validated binding"
        );
        finalized.push(
            verify_dynamic_checkpoint(
                &ordinary,
                &response_item.response,
                ordinary_validated.required_signatures(),
                *item.effect_hash.as_bytes(),
                item.review_hash,
                proof,
                signature,
            )
            .with_context(|| format!("verify runtime checkpoint item {index}"))?,
        );
    }

    let items = request
        .items
        .iter()
        .zip(&response.items)
        .zip(&finalized)
        .map(|((item, response_item), transaction)| {
            json!({
                "index": item.index,
                "requestId": hex::encode(item.request_id.as_bytes()),
                "requestDigest": hex::encode(item.request_digest.as_bytes()),
                "reviewHash": hex::encode(item.review_hash.as_bytes()),
                "effectHash": hex::encode(item.effect_hash.as_bytes()),
                "originalBoundToRequest": true,
                "immutableRequestBound": true,
                "signedCheckpointBound": true,
                "provenCheckpointBound": true,
                "txid": hex::encode(transaction.txid.iter().rev().copied().collect::<Vec<_>>()),
                "nativeTxid": hex::encode(transaction.txid),
                "signatureCount": response_item.response.signatures.len(),
            })
        })
        .collect::<Vec<_>>();
    Ok(json!({
        "schema": "vault.independent-batch-captured-response-verification.v1",
        "profile": PROFILE,
        "itemCount": request.items.len(),
        "batchId": hex::encode(request.batch_id.as_bytes()),
        "batchDigest": hex::encode(request.batch_digest.as_bytes()),
        "reviewHash": hex::encode(parent_review_hash),
        "recipientTotalZat": request.total_recipient_zat,
        "feeZat": request.total_fee_zat,
        "totalDebitZat": request.total_debit_zat,
        "items": items,
    }))
}

fn compact_signer_view(original: Pczt) -> Result<Vec<u8>> {
    use zcash_client_backend::data_api::wallet::{SignerView, redact_pczt_for_signer};

    let view = redact_pczt_for_signer(&original, SignerView::Compact);
    let view = Redactor::new(view)
        .redact_global_with(|mut global| {
            global.redact_proprietary(VIZOR_OWNER_KEY);
        })
        .finish();
    ensure!(
        view.global().proprietary().is_empty()
            && view
                .transparent()
                .inputs()
                .iter()
                .all(|input| input.proprietary().is_empty())
            && view
                .transparent()
                .outputs()
                .iter()
                .all(|output| output.proprietary().is_empty())
            && view
                .sapling()
                .spends()
                .iter()
                .all(|spend| spend.proprietary().is_empty())
            && view
                .sapling()
                .outputs()
                .iter()
                .all(|output| output.proprietary().is_empty())
            && view
                .orchard()
                .actions()
                .iter()
                .chain(view.ironwood().actions())
                .all(|action| {
                    action.spend().proprietary().is_empty()
                        && action.output().proprietary().is_empty()
                }),
        "durable original signer view retained proprietary fields"
    );
    view.serialize()
        .map_err(|error| anyhow::anyhow!("serialize durable original signer view: {error:?}"))
}

fn read_bounded(path: &Path, maximum: usize, label: &str) -> Result<Vec<u8>> {
    let mut bytes = Vec::with_capacity(maximum.min(4096) + 1);
    File::open(path)?
        .take(maximum as u64 + 1)
        .read_to_end(&mut bytes)?;
    ensure!(bytes.len() <= maximum, "captured {label} is oversized");
    Ok(bytes)
}

fn decode_pczt_batch(bytes: &[u8], expected_count: usize, label: &str) -> Result<Vec<Vec<u8>>> {
    ensure!(
        bytes.len() <= MAX_PCZT_BATCH_BYTES,
        "captured {label} batch is oversized"
    );
    ensure!(
        bytes.get(..4) == Some(b"VLB1"),
        "captured {label} batch is invalid"
    );
    ensure!(bytes.len() >= 8, "captured {label} batch is truncated");
    let count = u32::from_le_bytes(bytes[4..8].try_into().expect("four bytes")) as usize;
    ensure!(
        count == expected_count,
        "{label} batch item count is invalid"
    );
    let mut cursor = 8usize;
    let mut pczts = Vec::with_capacity(count);
    for _ in 0..count {
        let length_end = cursor
            .checked_add(4)
            .with_context(|| format!("captured {label} batch length overflow"))?;
        ensure!(
            length_end <= bytes.len(),
            "captured {label} batch is truncated"
        );
        let length =
            u32::from_le_bytes(bytes[cursor..length_end].try_into().expect("four bytes")) as usize;
        ensure!(
            (1..=vault_protocol::MAX_PCZT_BYTES).contains(&length),
            "{label} PCZT length is invalid"
        );
        let end = length_end
            .checked_add(length)
            .with_context(|| format!("captured {label} batch length overflow"))?;
        ensure!(end <= bytes.len(), "captured {label} batch is truncated");
        pczts.push(bytes[length_end..end].to_vec());
        cursor = end;
    }
    ensure!(
        cursor == bytes.len(),
        "captured {label} batch has trailing bytes"
    );
    Ok(pczts)
}
