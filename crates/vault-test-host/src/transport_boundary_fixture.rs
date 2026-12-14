//! Host-only source-part boundary carriers for one unchanged producer request.
//!
//! The accepted carrier reaches the transport's source-part ceiling; it is not
//! a claim that this producer request reaches the PCZT or envelope byte ceiling.

use std::{fs, path::Path, time::Duration};

use anyhow::{Context, Result, ensure};
use qrcode::{EcLevel, QrCode};
use serde_json::json;
use sha2::{Digest, Sha256};
use vault_protocol::{
    DEFAULT_FRAGMENT_DATA_BYTES, Error, MAX_FRAGMENT_DATA_BYTES,
    MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS, MAX_UR_FRAGMENT_BYTES, UrFragmentEncoder,
    UrMessageType,
    signing_round::{
        SigningRoundRequest, SigningRoundRequestReassembler, SigningRoundRequestReceiveStatus,
    },
};

use crate::ufvk_round_measurement;

struct Carriers {
    request: SigningRoundRequest,
    payload: Vec<u8>,
    at_limit: Vec<String>,
    over_limit: Vec<String>,
    ordinary_cycle: Vec<String>,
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
    let payload = envelope;
    let data_for = |parts: usize| -> Result<usize> {
        (1..=MAX_FRAGMENT_DATA_BYTES)
            .rev()
            .find(|bytes| payload.len().div_ceil(*bytes) == parts)
            .context("producer request cannot represent the exact source-part boundary")
    };
    let at_limit_data_bytes = data_for(MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS as usize)?;
    let over_limit_data_bytes = data_for(MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS as usize + 1)?;
    let bounded = |data_bytes| -> Result<Vec<String>> {
        let mut encoder = UrFragmentEncoder::for_signing_round_request(&request, data_bytes)?;
        (0..encoder.fragment_count())
            .map(|_| encoder.next_fragment().map_err(Into::into))
            .collect()
    };
    let at_limit = bounded(at_limit_data_bytes)?;
    ensure!(
        matches!(
            UrFragmentEncoder::for_signing_round_request(&request, over_limit_data_bytes),
            Err(Error::FragmentCountLimit(count)) if count == MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS + 1
        ),
        "bounded producer encoder did not reject one-over source parts"
    );
    // The raw upstream UR encoder deliberately bypasses only the product's
    // source-part admission cap to construct a valid but over-budget carrier.
    let mut encoder = ur::Encoder::new(
        &payload,
        over_limit_data_bytes,
        UrMessageType::RoundRequest.as_str(),
    )
    .map_err(|error| anyhow::anyhow!("create one-over carrier: {error:?}"))?;
    ensure!(
        encoder.fragment_count() == MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS as usize + 1,
        "one-over carrier count differs"
    );
    let over_limit = (0..encoder.fragment_count())
        .map(|_| {
            encoder
                .next_part()
                .map_err(|error| anyhow::anyhow!("encode one-over carrier: {error:?}"))
        })
        .collect::<Result<Vec<_>>>()?;
    let ordinary_cycle = bounded(DEFAULT_FRAGMENT_DATA_BYTES)?;
    for frame in at_limit.iter().chain(&over_limit).chain(&ordinary_cycle) {
        ensure!(
            frame.len() <= MAX_UR_FRAGMENT_BYTES,
            "frame exceeds text cap"
        );
        QrCode::with_error_correction_level(frame.as_bytes(), EcLevel::M)
            .context("carrier is not renderable as a QR at level M")?;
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
    let account_export = vault_protocol::Message::AccountExport(source.pairing).encode()?;
    fs::create_dir(destination).context("boundary fixture destination must be fresh")?;
    fs::write(destination.join("request.cbor"), &request)?;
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
        let frame_bytes = serde_json::to_vec_pretty(&json!({
            "schema": "seal.source-part-carrier.v1", "syntheticOnly": true,
            "urType": UrMessageType::RoundRequest.as_str(),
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
            "urTypes": {
                "account": UrMessageType::Account.as_str(),
                "roundRequest": UrMessageType::RoundRequest.as_str(),
                "roundResponse": UrMessageType::RoundResponse.as_str(),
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
    let mut raw = ur::Decoder::default();
    for frame in &carriers.over_limit {
        raw.receive(frame)
            .map_err(|error| anyhow::anyhow!("raw UR decode: {error:?}"))?;
    }
    ensure!(
        raw.complete(),
        "one-over carrier is not a complete upstream UR message"
    );
    ensure!(
        raw.message()
            .map_err(|error| anyhow::anyhow!("raw UR result: {error:?}"))?
            == Some(carriers.payload.clone()),
        "one-over carrier rewrites the producer request"
    );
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
                if request.as_ref() == &carriers.request && request.encode()? == carriers.payload),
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
mod tests {
    use super::*;

    #[test]
    fn real_producer_request_reaches_source_limit_and_one_over_resets_before_retry() {
        let carriers = carriers().unwrap();
        assert_eq!(carriers.at_limit.len(), 180);
        assert_eq!(carriers.over_limit.len(), 181);
        // 66,025 independent request bytes, with 800-byte source parts.
        assert_eq!(carriers.ordinary_cycle.len(), 83);
        verify_carriers(&carriers).unwrap();
    }

    #[test]
    fn writing_boundary_fixtures_never_replaces_an_existing_destination() {
        let root = tempfile::tempdir().unwrap();
        let destination = root.path().join("fixture");
        write_fixtures(&destination).unwrap();
        let manifest = fs::read(destination.join("manifest.json")).unwrap();
        assert!(write_fixtures(&destination).is_err());
        assert_eq!(
            fs::read(destination.join("manifest.json")).unwrap(),
            manifest
        );
    }
}
