//! Host-only source-part boundary carriers for one unchanged producer request.
//!
//! The accepted carrier reaches the transport's source-part ceiling; it is not
//! a claim that this producer request reaches the PCZT or envelope byte ceiling.

use std::{fs, path::Path, time::Duration};

use crate::binary_qr;
use anyhow::{Context, Result, ensure};
use serde_json::json;
use sha2::{Digest, Sha256};
use vizor_vault_protocol::{
    DEFAULT_FRAGMENT_DATA_BYTES, Error, MAX_QR_FRAME_BYTES, MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS,
    MessageKind, QrFrameEncoder,
    signing_round::{
        SigningRoundRequest, SigningRoundRequestReassembler, SigningRoundRequestReceiveStatus,
    },
};

use crate::ufvk_round_measurement;

struct Carriers {
    request: SigningRoundRequest,
    payload: Vec<u8>,
    at_limit: Vec<zeroize::Zeroizing<Vec<u8>>>,
    over_limit: Vec<zeroize::Zeroizing<Vec<u8>>>,
    ordinary_cycle: Vec<zeroize::Zeroizing<Vec<u8>>>,
    at_limit_data_bytes: usize,
    over_limit_data_bytes: usize,
}

fn carriers() -> Result<Carriers> {
    let source = ufvk_round_measurement::public_testnet_source_part_round()?;
    let request = source.request;
    let envelope = request.encode()?;
    ensure!(
        SigningRoundRequest::decode(&envelope)?.encode()? == envelope,
        "producer signing-round request is not canonical"
    );
    let payload = binary_qr::body(QrFrameEncoder::for_signing_round_request(
        &request,
        DEFAULT_FRAGMENT_DATA_BYTES,
    )?)?;
    let count = MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS as usize;
    // Exact K values cannot always be selected by dividing by an even byte budget.
    let at_limit_data_bytes = payload.len().div_ceil(2 * count) * 2;
    let over_limit_data_bytes = payload.len().div_ceil(2 * (count + 1)) * 2;
    let at_limit = binary_qr::originals(4, &payload, count, 1)?;
    let over_limit = binary_qr::originals(4, &payload, count + 1, 1)?;
    let ordinary_cycle = binary_qr::originals(
        4,
        &payload,
        payload.len().div_ceil(DEFAULT_FRAGMENT_DATA_BYTES),
        1,
    )?;
    for frame in at_limit.iter().chain(&over_limit).chain(&ordinary_cycle) {
        ensure!(
            frame.len() <= MAX_QR_FRAME_BYTES,
            "frame exceeds the byte limit"
        );
        binary_qr::render(frame).context("carrier is not renderable as a QR at level M")?;
    }
    Ok(Carriers {
        request,
        payload,
        at_limit,
        over_limit,
        ordinary_cycle,
        at_limit_data_bytes,
        over_limit_data_bytes,
    })
}

pub fn write_fixtures(destination: &Path) -> Result<()> {
    let carriers = carriers()?;
    verify_carriers(&carriers)?;
    let source = ufvk_round_measurement::public_testnet_source_part_round()?;
    ensure!(
        source.request.encode()? == carriers.request.encode()?,
        "source-part builder drifted"
    );
    let review = serde_json::to_vec_pretty(&source.review_oracle)?;
    let request = carriers.request.encode()?;
    let account_export =
        vizor_vault_protocol::Message::AccountExport(source.pairing).encode_zeroizing()?;
    fs::create_dir(destination).context("boundary fixture destination must be fresh")?;
    fs::write(destination.join("request.pb"), &request)?;
    fs::write(destination.join("expected-review-oracle.json"), &review)?;
    let mut records = Vec::new();
    for (name, frames, data_bytes, admission) in [
        (
            "at-source-limit",
            &carriers.at_limit,
            carriers.at_limit_data_bytes,
            "review",
        ),
        (
            "over-source-limit",
            &carriers.over_limit,
            carriers.over_limit_data_bytes,
            "transport_limit",
        ),
        (
            "recovery-request",
            &carriers.ordinary_cycle,
            DEFAULT_FRAGMENT_DATA_BYTES,
            "review",
        ),
    ] {
        let folder = destination.join(name);
        fs::create_dir(&folder)?;
        let frame_bytes = serde_json::to_vec(&json!({
            "schema": "seal.source-part-carrier.v1", "syntheticOnly": true,
            "kind": MessageKind::RoundRequest as u8,
            "frames": frames, "primarySourceParts": frames.len(),
            "fragmentDataBytes": data_bytes,
        }))?;
        fs::write(folder.join("frames.json"), &frame_bytes)?;
        records.push(json!({
            "case": name, "frames": format!("{name}/frames.json"),
            "primarySourceParts": frames.len(), "fragmentDataBytes": data_bytes,
            "framesSha256": hex::encode(Sha256::digest(&frame_bytes)),
            "appAdmission": admission,
            "firstFrameRejects": name == "over-source-limit",
        }));
    }
    fs::write(
        destination.join("manifest.json"),
        serde_json::to_vec_pretty(&json!({
            "schema": "seal.source-part-boundary-fixtures.v2", "syntheticOnly": true,
            "sourceBuilder": "public-testnet-account-export-orchard-transparent-signing-round-v1",
            "referenceWallet": "testnet-bip39-zero256-empty-passphrase-account-0",
            "sourceAccountExportSha256": hex::encode(Sha256::digest(&account_export)),
            "kinds": {
                "account": MessageKind::Account as u8,
                "roundRequest": MessageKind::RoundRequest as u8,
                "roundResponse": MessageKind::RoundResponse as u8,
            },
            "accountCommitment": hex::encode(carriers.request.account_commitment().as_bytes()),
            "requestBytes": request.len(),
            "requestSha256": hex::encode(Sha256::digest(&request)),
            "reviewOracleSha256": hex::encode(Sha256::digest(&review)),
            "memberCount": source.member_count,
            "requiredSignatures": source.required_signatures,
            "sourcePartLimit": MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS,
            "sameCanonicalRequestForEveryCarrier": true, "cases": records,
            "scope": "canonical signing-round request at source-part limit, one over, and normal-cycle recovery",
            "notEstablished": ["maximum-byte PCZT or envelope", "phone camera throughput", "physical device support"],
        }))?,
    )?;
    Ok(())
}

fn verify_carriers(carriers: &Carriers) -> Result<()> {
    for frames in [
        &carriers.over_limit,
        &carriers.at_limit,
        &carriers.ordinary_cycle,
    ] {
        ensure!(
            binary_qr::reconstruct(frames)? == carriers.payload,
            "source-part carrier changed body"
        );
    }
    let mut bounded = SigningRoundRequestReassembler::new();
    ensure!(
        matches!(
            bounded.receive(&carriers.at_limit[0], Duration::ZERO)?,
            SigningRoundRequestReceiveStatus::Pending {
                unique_fragments: 1,
                expected_fragments: MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS
            }
        ),
        "at-limit first frame was not accepted"
    );
    ensure!(
        matches!(bounded.receive(&carriers.over_limit[0], Duration::from_millis(1)),
        Err(Error::FragmentCountLimit(count)) if count == MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS + 1),
        "one-over first frame did not reject"
    );
    for (index, frame) in carriers.at_limit.iter().enumerate() {
        let result = bounded.receive(frame, Duration::from_millis(index as u64 + 2))?;
        if index + 1 == carriers.at_limit.len() {
            ensure!(
                matches!(result, SigningRoundRequestReceiveStatus::Complete(ref request) if request.as_ref() == &carriers.request),
                "at-limit carrier does not recover the exact producer request"
            );
        } else {
            ensure!(
                matches!(result, SigningRoundRequestReceiveStatus::Pending { unique_fragments, expected_fragments: MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS }
                if unique_fragments == index + 1),
                "reassembly was not clean after rejection"
            );
        }
    }
    let mut ordinary = SigningRoundRequestReassembler::new();
    ensure!(
        !carriers.ordinary_cycle.is_empty(),
        "empty default source cycle"
    );
    for (index, frame) in carriers.ordinary_cycle.iter().enumerate() {
        let result = ordinary.receive(frame, Duration::from_millis(index as u64))?;
        if index + 1 == carriers.ordinary_cycle.len() {
            ensure!(
                matches!(result, SigningRoundRequestReceiveStatus::Complete(ref request)
                if request.as_ref() == &carriers.request && request.encode()? == carriers.request.encode()?),
                "default source cycle does not recover the exact producer bytes"
            );
        } else {
            ensure!(
                matches!(result, SigningRoundRequestReceiveStatus::Pending { unique_fragments, expected_fragments }
                if unique_fragments == index + 1 && expected_fragments as usize == carriers.ordinary_cycle.len()),
                "default source cycle completion order changed"
            );
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests;
