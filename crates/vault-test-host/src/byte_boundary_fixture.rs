//! Deterministic byte-boundary carriers derived from one real producer request.
//!
//! The accepted 64-KiB PCZT is a metadata-only mutation. The recovery request
//! is the unchanged producer artifact; the remaining inputs are explicit
//! synthetic boundary vectors.

use std::{fs, path::Path, time::Duration};

use anyhow::{Context, Result, bail, ensure};
use pczt::{
    Pczt,
    roles::{redactor::Redactor, updater::Updater},
};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use vault_core::spend::{SpendPolicy, SpendReview, SpendScope};
use vault_protocol::{
    Error, MAX_SIGNING_ENVELOPE_BYTES,
    MAX_SIGNING_ROUND_REQUEST_CUMULATIVE_UR_BYTES as MAX_CUMULATIVE_UR_BYTES,
    MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS as MAX_FRAGMENT_COUNT, MAX_UR_FRAGMENT_BYTES, Message,
    NetworkId, ReceiveStatus, SigningRequest, UrMessageType, UrReassembler,
};

use crate::{
    native_immediate_corpus::{self, NativeImmediateCase},
    spend_review,
};

const PCZT_LIMIT: usize = 64 * 1024;
const BOUNDARY_FRAGMENT_BYTES: usize = 1024;
const RECOVERY_FRAGMENT_BYTES: usize = 200;
const MAX_CARRIER_JSON_BYTES: usize = 288 * 1024;
const MAX_MANIFEST_BYTES: usize = 16 * 1024;
const MAX_METADATA_ITEM_BYTES: usize = 1024;

struct Carrier {
    id: &'static str,
    payload: Vec<u8>,
    pczt_bytes: Option<usize>,
    fragment_data_bytes: usize,
    expected_terminal: &'static str,
    expected_packet_category: &'static str,
    protocol_terminal: Option<String>,
    expected_review: Option<Vec<u8>>,
    source_relation: &'static str,
}

pub fn write_fixtures(destination: &Path) -> Result<()> {
    ensure!(
        !destination.exists(),
        "destination already exists: {}",
        destination.display()
    );
    fs::create_dir(destination).context("byte-boundary fixture destination must be fresh")?;
    let result = write_fixtures_inner(destination);
    if result.is_err() {
        let _ = fs::remove_dir_all(destination);
    }
    result
}

fn write_fixtures_inner(destination: &Path) -> Result<()> {
    let source = NativeImmediateCase::TestnetSeventeen;
    let source_validated = native_immediate_corpus::validate_case(source)?;
    let source_round =
        vault_protocol::signing_round::SigningRoundRequest::decode(source.request_bytes())?;
    ensure!(
        source_round.encode()? == source.request_bytes(),
        "source round is not canonical"
    );
    ensure!(
        source_round.children().len() == 1,
        "single member source round"
    );
    let source_request = source_round.children()[0].request();
    let boundary_pczt = exact_boundary_pczt(source_request.pczt())?;
    ensure!(
        boundary_pczt.len() == PCZT_LIMIT,
        "PCZT boundary construction drifted"
    );
    let boundary_request = SigningRequest::new(
        source_validated.request.request_id,
        source_validated.request.network,
        source_validated.request.account_commitment,
        boundary_pczt.clone(),
    )?;
    let boundary_payload =
        crate::round_fixture::single_request(boundary_request.clone())?.encode()?;

    let pairing = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::Account.as_str(),
        &source.account_export_bytes()?,
    )?;
    let Message::AccountExport(pairing) = pairing else {
        bail!("Immediate account artifact is not an account export")
    };
    let account =
        vault_core::signing_account::SigningAccountContext::from_account_export(&pairing)?;
    let boundary_validated = account.validate_member(
        SpendPolicy::provisional(NetworkId::Testnet),
        &boundary_request,
        SpendScope::Single,
    )?;
    ensure_economic_invariance(&source_validated.review, boundary_validated.review())?;
    ensure!(
        source_validated.effect_hash == *boundary_validated.effect_hash(),
        "metadata mutation changed the transaction effect"
    );
    ensure!(
        source_validated.review_hash != *boundary_validated.review_hash(),
        "boundary review hash unexpectedly equals the producer review hash"
    );
    let boundary_review = spend_review::encode(
        boundary_validated.review(),
        boundary_validated.review_hash().as_bytes(),
    )?;
    let recovery_review = spend_review::encode(
        &source_validated.review,
        source_validated.review_hash.as_bytes(),
    )?;

    let mut over_pczt = boundary_pczt.clone();
    over_pczt.push(0);
    let over_pczt_payload = raw_round_request_envelope(&source_validated.request, &over_pczt);
    let at_envelope = raw_structural_envelope(MAX_SIGNING_ENVELOPE_BYTES);
    let over_envelope = raw_structural_envelope(MAX_SIGNING_ENVELOPE_BYTES + 1);

    let carriers = [
        Carrier {
            id: "pczt-at-limit",
            payload: boundary_payload,
            pczt_bytes: Some(PCZT_LIMIT),
            fragment_data_bytes: BOUNDARY_FRAGMENT_BYTES,
            expected_terminal: "preflightComplete",
            expected_packet_category: "review",
            protocol_terminal: None,
            expected_review: Some(boundary_review),
            source_relation: "metadata-only mutation of test-immediate-17",
        },
        Carrier {
            id: "pczt-over-limit",
            payload: over_pczt_payload,
            pczt_bytes: Some(PCZT_LIMIT + 1),
            fragment_data_bytes: BOUNDARY_FRAGMENT_BYTES,
            expected_terminal: "resource_limit",
            expected_packet_category: "resource_limit",
            protocol_terminal: Some(format!("{:?}", Error::PcztTooLarge(PCZT_LIMIT + 1))),
            expected_review: None,
            source_relation: "synthetic one-byte extension of the metadata boundary PCZT",
        },
        Carrier {
            id: "envelope-at-limit",
            payload: at_envelope,
            pczt_bytes: None,
            fragment_data_bytes: BOUNDARY_FRAGMENT_BYTES,
            expected_terminal: "invalid_input",
            expected_packet_category: "invalid_input",
            protocol_terminal: Some("structural_error".to_owned()),
            expected_review: None,
            source_relation: "synthetic incomplete sign-request map with trailing bytes",
        },
        Carrier {
            id: "envelope-over-limit",
            payload: over_envelope,
            pczt_bytes: None,
            fragment_data_bytes: BOUNDARY_FRAGMENT_BYTES,
            expected_terminal: "resource_limit",
            expected_packet_category: "resource_limit",
            protocol_terminal: Some(format!(
                "{:?}",
                Error::ClaimedMessageLength((MAX_SIGNING_ENVELOPE_BYTES + 1) as u32)
            )),
            expected_review: None,
            source_relation: "synthetic incomplete sign-request map one byte above the cap",
        },
    ];

    let mut case_records = Vec::new();
    for carrier in &carriers {
        case_records.push(write_carrier(destination, carrier)?);
    }
    let recovery = Carrier {
        id: "recovery-request",
        payload: source.request_bytes().to_vec(),
        pczt_bytes: Some(source_request.pczt().len()),
        fragment_data_bytes: RECOVERY_FRAGMENT_BYTES,
        expected_terminal: "preflightComplete",
        expected_packet_category: "review",
        protocol_terminal: None,
        expected_review: Some(recovery_review),
        source_relation: "exact unchanged test-immediate-17 producer request",
    };
    let recovery_record = write_carrier(destination, &recovery)?;

    let manifest = serde_json::to_vec_pretty(&json!({
        "schema": "seal.byte-boundary-fixtures.v1",
        "syntheticOnly": true,
        "sourceCase": source.label(),
        "sourceIndexSha256": native_immediate_corpus::index_sha256(),
        "sourceRequestSha256": digest_hex(source.request_bytes()),
        "sourceRequestBytes": source.request_bytes().len(),
        "sourcePcztBytes": source_request.pczt().len(),
        "sourcePcztSha256": digest_hex(source_request.pczt()),
        "limits": {
            "pcztBytes": PCZT_LIMIT,
            "envelopeBytes": MAX_SIGNING_ENVELOPE_BYTES,
            "fragmentDataBytes": BOUNDARY_FRAGMENT_BYTES,
            "sourceParts": MAX_FRAGMENT_COUNT,
            "fragmentTextBytes": MAX_UR_FRAGMENT_BYTES,
            "cumulativeBridgeBytes": MAX_CUMULATIVE_UR_BYTES,
        },
        "metadataMutation": {
            "scope": "global proprietary",
            "maxKeyBytes": MAX_METADATA_ITEM_BYTES,
            "maxValueBytes": MAX_METADATA_ITEM_BYTES,
            "exactPcztBytes": PCZT_LIMIT,
            "economicInvariant": true,
            "unchangedProducerRequest": false,
            "requestDigestChanges": true,
            "reviewHashChanges": true,
        },
        "cases": case_records,
        "recovery": recovery_record,
        "notEstablished": [
            "the PCZT-at-limit vector is an unchanged producer request",
            "the raw envelope vectors are valid protocol messages or transactions",
            "phone camera throughput or physical-device support",
        ],
    }))?;
    ensure!(
        manifest.len() <= MAX_MANIFEST_BYTES,
        "byte-boundary manifest exceeds 16 KiB"
    );
    fs::write(destination.join("manifest.json"), manifest)?;
    Ok(())
}

fn exact_boundary_pczt(source: &[u8]) -> Result<Vec<u8>> {
    let parsed =
        Pczt::parse(source).map_err(|error| anyhow::anyhow!("parse source PCZT: {error:?}"))?;
    for full_entries in 0..=64 {
        for key_padding in 0..=16 {
            let mut low = 0;
            let mut high = MAX_METADATA_ITEM_BYTES;
            while low <= high {
                let tail = low + (high - low) / 2;
                let candidate = padded_pczt(&parsed, full_entries, key_padding, tail)?;
                match candidate.len().cmp(&PCZT_LIMIT) {
                    std::cmp::Ordering::Equal => return Ok(candidate),
                    std::cmp::Ordering::Less => low = tail + 1,
                    std::cmp::Ordering::Greater => {
                        if tail == 0 {
                            break;
                        }
                        high = tail - 1;
                    }
                }
            }
        }
    }
    bail!("could not construct an exact 64-KiB PCZT from bounded metadata entries")
}

fn padded_pczt(
    parsed: &Pczt,
    full_entries: usize,
    key_padding: usize,
    tail: usize,
) -> Result<Vec<u8>> {
    let updated = Updater::new(parsed.clone())
        .update_global_with(|mut global| {
            for index in 0..full_entries {
                global.set_proprietary(
                    format!("seal.test/byte-boundary/{index:03}"),
                    vec![index as u8; MAX_METADATA_ITEM_BYTES],
                );
            }
            global.set_proprietary(
                format!("seal.test/byte-boundary/tail{}", "x".repeat(key_padding)),
                vec![0xa5; tail],
            );
        })
        .finish();
    Redactor::new(updated)
        .redact_ironwood_with(|mut bundle| bundle.compact_resolvable_fields())
        .finish()
        .serialize()
        .map_err(|error| anyhow::anyhow!("serialize boundary PCZT: {error:?}"))
}

fn ensure_economic_invariance(source: &SpendReview, boundary: &SpendReview) -> Result<()> {
    ensure!(
        source.network == boundary.network
            && source.account_commitment == boundary.account_commitment
            && source.transaction_version == boundary.transaction_version
            && source.consensus_branch_id == boundary.consensus_branch_id
            && source.expiry_height == boundary.expiry_height
            && source.scope == boundary.scope
            && source.effect_hash == boundary.effect_hash
            && source.shielded_sighash == boundary.shielded_sighash
            && source.inputs == boundary.inputs
            && source.outputs == boundary.outputs
            && source.pool_balances == boundary.pool_balances
            && source.fee_zat == boundary.fee_zat
            && source.conventional_fee_zat == boundary.conventional_fee_zat
            && source.fee_overpay_zat == boundary.fee_overpay_zat
            && source.external_payment_zat == boundary.external_payment_zat
            && source.external_debit_zat == boundary.external_debit_zat
            && source.required_signatures == boundary.required_signatures
            && source.action_counts == boundary.action_counts
            && source.resource_usage.total_actions == boundary.resource_usage.total_actions
            && source.resource_usage.required_signatures
                == boundary.resource_usage.required_signatures,
        "metadata mutation changed economic review fields"
    );
    ensure!(
        source.request_digest != boundary.request_digest
            && source.resource_usage.signer_pczt_bytes != boundary.resource_usage.signer_pczt_bytes,
        "metadata mutation did not change request-bound review fields"
    );
    Ok(())
}

fn raw_round_request_envelope(source: &SigningRequest, pczt: &[u8]) -> Vec<u8> {
    let round =
        crate::round_fixture::single_request(source.clone()).expect("public source request");
    let mut encoder = minicbor::Encoder::new(Vec::new());
    encoder
        .map(4)
        .unwrap()
        .u8(2)
        .unwrap()
        .bytes(round.operation_id().as_bytes())
        .unwrap()
        .u8(3)
        .unwrap()
        .u8(round.network() as u8)
        .unwrap()
        .u8(4)
        .unwrap()
        .bytes(round.account_commitment().as_bytes())
        .unwrap()
        .u8(9)
        .unwrap()
        .array(1)
        .unwrap()
        .map(4)
        .unwrap()
        .u8(1)
        .unwrap()
        .u32(0)
        .unwrap()
        .u8(2)
        .unwrap()
        .bytes(source.request_id.as_bytes())
        .unwrap()
        .u8(3)
        .unwrap()
        .bytes(pczt)
        .unwrap()
        .u8(4)
        .unwrap()
        .bytes(source.request_digest.as_bytes())
        .unwrap();
    encoder.into_writer()
}

fn raw_structural_envelope(length: usize) -> Vec<u8> {
    let mut bytes = vec![0; length];
    bytes[..3].copy_from_slice(&[0xa1, 0x02, 0x00]);
    bytes
}

fn write_carrier(destination: &Path, carrier: &Carrier) -> Result<Value> {
    let frames = frames_for_raw_envelope(&carrier.payload, carrier.fragment_data_bytes)?;
    let observed = reassemble(&frames);
    match (&carrier.protocol_terminal, observed) {
        (None, Ok(Message::SigningRoundRequest(_))) => {}
        (Some(expected), Err(_)) if expected == "structural_error" => {}
        (Some(expected), Err(actual)) if *expected == format!("{actual:?}") => {}
        (None, Ok(_)) => bail!("{} completed as the wrong message kind", carrier.id),
        (None, Err(error)) => bail!("{} unexpectedly failed: {error:?}", carrier.id),
        (Some(expected), Ok(_)) => {
            bail!("{} unexpectedly completed; expected {expected}", carrier.id)
        }
        (Some(expected), Err(actual)) => {
            bail!("{} failed as {actual:?}; expected {expected}", carrier.id)
        }
    }
    let directory = destination.join(carrier.id);
    fs::create_dir(&directory)?;
    let payload_path = format!("{}/payload.cbor", carrier.id);
    fs::write(destination.join(&payload_path), &carrier.payload)?;
    let frame_bytes = serde_json::to_vec_pretty(&json!({
        "schema": "seal.byte-boundary-carrier.v1",
        "syntheticOnly": true,
        "id": carrier.id,
        "sourceParts": frames.len(),
        "fragmentDataBytes": carrier.fragment_data_bytes,
        "frames": frames,
    }))?;
    ensure!(
        frame_bytes.len() <= MAX_CARRIER_JSON_BYTES,
        "{} carrier exceeds 288 KiB",
        carrier.id
    );
    let frames_path = format!("{}/frames.json", carrier.id);
    fs::write(destination.join(&frames_path), &frame_bytes)?;
    let review_fields = if let Some(review) = &carrier.expected_review {
        let path = format!("{}/expected-review.json", carrier.id);
        fs::write(destination.join(&path), review)?;
        (Value::String(path), Value::String(digest_hex(review)))
    } else {
        (Value::Null, Value::Null)
    };
    let accepted_attempts = if carrier.id == "envelope-over-limit" {
        0
    } else if carrier.protocol_terminal.is_none() {
        frames.len()
    } else {
        frames.len() - 1
    };
    let accepted_cumulative_bytes: usize =
        frames.iter().take(accepted_attempts).map(String::len).sum();
    let max_frame_bytes = frames.iter().map(String::len).max().unwrap_or_default();
    let cumulative_frame_bytes: usize = frames.iter().map(String::len).sum();
    ensure!(
        frames.len() <= MAX_FRAGMENT_COUNT as usize,
        "{} exceeds source-part cap",
        carrier.id
    );
    ensure!(
        max_frame_bytes <= MAX_UR_FRAGMENT_BYTES,
        "{} exceeds frame cap",
        carrier.id
    );
    ensure!(
        cumulative_frame_bytes <= MAX_CUMULATIVE_UR_BYTES,
        "{} exceeds cumulative cap",
        carrier.id
    );
    let wire = crate::binary_qr::reconstruct(&frames)?;
    Ok(json!({
        "id": carrier.id,
        "frames": frames_path,
        "framesSha256": digest_hex(&frame_bytes),
        "framesJsonBytes": frame_bytes.len(),
        "payload": payload_path,
        "payloadSha256": digest_hex(&carrier.payload),
        "payloadBytes": carrier.payload.len(),
        "pcztBytes": carrier.pczt_bytes,
        "protobufBytes": wire.len(),
        "protobufSha256": digest_hex(&wire),
        "sourceParts": frames.len(),
        "fragmentDataBytes": carrier.fragment_data_bytes,
        "deliveredAttempts": (accepted_attempts+1).min(frames.len()),
        "acceptedAttempts": accepted_attempts,
        "acceptedCumulativeBytes": accepted_cumulative_bytes,
        "maxFrameBytes": max_frame_bytes,
        "cumulativeFrameBytes": cumulative_frame_bytes,
        "expectedTerminal": carrier.expected_terminal,
        "expectedPacketCategory": carrier.expected_packet_category,
        "protocolTerminal": carrier.protocol_terminal,
        "expectedReview": review_fields.0,
        "expectedReviewSha256": review_fields.1,
        "canonicalQrFrames": true,
        "canonicalProtocolMessage": carrier.protocol_terminal.is_none(),
        "sourceRelation": carrier.source_relation,
    }))
}

fn frames_for_raw_envelope(envelope: &[u8], fragment_data_bytes: usize) -> Result<Vec<String>> {
    let body = if let Ok(encoder) = vault_protocol::UrFragmentEncoder::from_encoded_message(
        UrMessageType::RoundRequest,
        envelope,
        fragment_data_bytes,
    ) {
        crate::binary_qr::body(encoder)?
    } else if envelope.first() == Some(&0xa4) {
        // Unchecked single-child fixture. Retain even the deliberately
        // oversized PCZT so the accepting code must enforce its own limit.
        use crate::binary_qr::field;
        let mut input = minicbor::Decoder::new(envelope);
        ensure!(input.map()? == Some(4) && input.u8()? == 2);
        let mut proto = Vec::new();
        field(&mut proto, 18, input.bytes()?);
        ensure!(input.u8()? == 3);
        proto.extend_from_slice(&[24, input.u8()?]);
        ensure!(input.u8()? == 4);
        field(&mut proto, 34, input.bytes()?);
        ensure!(
            input.u8()? == 9
                && input.array()? == Some(1)
                && input.map()? == Some(4)
                && input.u8()? == 1
                && input.u32()? == 0
        );
        let mut child = Vec::new();
        for key in 2..=4 {
            ensure!(input.u8()? == key);
            field(&mut child, key * 8 + 2, input.bytes()?);
        }
        ensure!(input.position() == envelope.len());
        field(&mut proto, 74, &child);
        proto
    } else {
        // The length-only cases must carry malformed Protobuf even at the exact cap.
        let mut proto = vec![0; envelope.len()];
        proto[..2].copy_from_slice(&[18, 1]);
        proto
    };
    crate::binary_qr::originals(4, &body, body.len().div_ceil(fragment_data_bytes), 1)
}

fn reassemble(frames: &[String]) -> Result<Message, Error> {
    let mut owner = UrReassembler::new_for(UrMessageType::RoundRequest);
    for (index, frame) in frames.iter().enumerate() {
        match owner.receive(frame, Duration::from_millis(index as u64))? {
            ReceiveStatus::Incomplete { .. } | ReceiveStatus::Duplicate { .. } => {}
            ReceiveStatus::Complete(message) if index + 1 == frames.len() => return Ok(message),
            ReceiveStatus::Complete(_) => return Err(Error::InvalidUrFraming),
        }
    }
    Err(Error::InvalidUrFraming)
}

fn digest_hex(bytes: &[u8]) -> String {
    hex::encode(Sha256::digest(bytes))
}

#[cfg(test)]
mod tests;
