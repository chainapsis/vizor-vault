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
    Error, MAX_FRAGMENT_COUNT, MAX_FRAGMENT_DATA_BYTES, MAX_UR_FRAGMENT_BYTES, Message,
    ReceiveStatus, UR_TYPE, UrFragmentEncoder, UrReassembler,
};

use crate::native_immediate_corpus::{self, NativeImmediateCase};

struct Carriers {
    message: Message,
    payload: Vec<u8>,
    at_limit: Vec<String>,
    over_limit: Vec<String>,
    ordinary_cycle: Vec<String>,
    at_limit_data_bytes: usize,
    over_limit_data_bytes: usize,
}

fn carriers() -> Result<Carriers> {
    let source = NativeImmediateCase::TestnetSeventeen;
    let validated = native_immediate_corpus::validate_case(source)?;
    ensure!(
        validated.review.required_signatures.len() == 17,
        "producer fixture no longer requires 17 signatures"
    );
    let message = Message::decode(source.request_bytes())?;
    ensure!(
        message.encode()? == source.request_bytes(),
        "producer request is not canonical"
    );
    let envelope = source.request_bytes();
    // Canonical ur:bytes wraps this existing, sub-64-KiB envelope in one CBOR
    // byte string. No transaction, review or digest field is rewritten.
    let length = u16::try_from(envelope.len()).context("boundary fixture envelope grew")?;
    let mut payload = vec![0x59];
    payload.extend_from_slice(&length.to_be_bytes());
    payload.extend_from_slice(envelope);
    let data_for = |parts: usize| -> Result<usize> {
        (1..=MAX_FRAGMENT_DATA_BYTES)
            .rev()
            .find(|bytes| payload.len().div_ceil(*bytes) == parts)
            .context("producer request cannot represent the exact source-part boundary")
    };
    let at_limit_data_bytes = data_for(MAX_FRAGMENT_COUNT as usize)?;
    let over_limit_data_bytes = data_for(MAX_FRAGMENT_COUNT as usize + 1)?;
    let bounded = |data_bytes| -> Result<Vec<String>> {
        let mut encoder = UrFragmentEncoder::new(&message, data_bytes)?;
        (0..encoder.fragment_count())
            .map(|_| encoder.next_fragment().map_err(Into::into))
            .collect()
    };
    let at_limit = bounded(at_limit_data_bytes)?;
    ensure!(
        matches!(
            UrFragmentEncoder::new(&message, over_limit_data_bytes),
            Err(Error::FragmentCountLimit(count)) if count == MAX_FRAGMENT_COUNT + 1
        ),
        "bounded producer encoder did not reject one-over source parts"
    );
    // The raw upstream UR encoder deliberately bypasses only the product's
    // source-part admission cap to construct a valid but over-budget carrier.
    let mut encoder = ur::Encoder::new(&payload, over_limit_data_bytes, UR_TYPE)
        .map_err(|error| anyhow::anyhow!("create one-over carrier: {error:?}"))?;
    ensure!(
        encoder.fragment_count() == MAX_FRAGMENT_COUNT as usize + 1,
        "one-over carrier count differs"
    );
    let over_limit = (0..encoder.fragment_count())
        .map(|_| {
            encoder
                .next_part()
                .map_err(|error| anyhow::anyhow!("encode one-over carrier: {error:?}"))
        })
        .collect::<Result<Vec<_>>>()?;
    let ordinary_cycle = bounded(200)?;
    for frame in at_limit.iter().chain(&over_limit).chain(&ordinary_cycle) {
        ensure!(
            frame.len() <= MAX_UR_FRAGMENT_BYTES,
            "frame exceeds text cap"
        );
        QrCode::with_error_correction_level(frame.as_bytes(), EcLevel::M)
            .context("carrier is not renderable as a QR at level M")?;
    }
    Ok(Carriers {
        message,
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
    let source = NativeImmediateCase::TestnetSeventeen;
    let validated = native_immediate_corpus::validate_case(source)?;
    let review =
        crate::schema2_review::encode(&validated.review, validated.review_hash.as_bytes())?;
    fs::create_dir(destination).context("boundary fixture destination must be fresh")?;
    fs::write(destination.join("request.cbor"), source.request_bytes())?;
    fs::write(destination.join("expected-review.json"), &review)?;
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
        ("recovery-request", &carriers.ordinary_cycle, 200, "review"),
    ] {
        let folder = destination.join(name);
        fs::create_dir(&folder)?;
        let frame_bytes = serde_json::to_vec_pretty(&json!({
            "schema": "seal.source-part-carrier.v1", "syntheticOnly": true,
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
            "schema": "seal.source-part-boundary-fixtures.v1", "syntheticOnly": true,
            "sourceCase": source.label(), "sourceProducerCommit": native_immediate_corpus::PRODUCER_COMMIT,
            "sourceIndexSha256": native_immediate_corpus::INDEX_SHA256,
            "requestBytes": source.request_bytes().len(),
            "requestSha256": hex::encode(Sha256::digest(source.request_bytes())),
            "expectedReviewSha256": hex::encode(Sha256::digest(&review)),
            "requiredSignatures": 17, "sourcePartLimit": MAX_FRAGMENT_COUNT,
            "sameCanonicalRequestForEveryCarrier": true, "cases": records,
            "scope": "producer request at source-part limit, one over, and normal-cycle recovery",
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
    let mut bounded = UrReassembler::new();
    ensure!(
        matches!(
            bounded.receive(&carriers.at_limit[0], Duration::ZERO)?,
            ReceiveStatus::Incomplete {
                unique_fragments: 1,
                expected_fragments: MAX_FRAGMENT_COUNT
            }
        ),
        "at-limit first frame was not accepted"
    );
    ensure!(
        matches!(bounded.receive(&carriers.over_limit[0], Duration::from_millis(1)),
        Err(Error::FragmentCountLimit(count)) if count == MAX_FRAGMENT_COUNT + 1),
        "one-over first frame did not reject"
    );
    for (index, frame) in carriers.at_limit.iter().enumerate() {
        let result = bounded.receive(frame, Duration::from_millis(index as u64 + 2))?;
        if index + 1 == carriers.at_limit.len() {
            ensure!(
                matches!(result, ReceiveStatus::Complete(ref message) if message == &carriers.message),
                "at-limit carrier does not recover the exact producer request"
            );
        } else {
            ensure!(
                matches!(result, ReceiveStatus::Incomplete { unique_fragments, expected_fragments: MAX_FRAGMENT_COUNT }
                if unique_fragments == index + 1),
                "reassembly was not clean after rejection"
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
        assert_eq!(carriers.at_limit.len(), 128);
        assert_eq!(carriers.over_limit.len(), 129);
        assert_eq!(carriers.ordinary_cycle.len(), 104);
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
