//! Host-only intake-budget carriers for one unchanged producer request.
//!
//! These fixtures exercise transport admission counters. They do not establish
//! a maximum PCZT or envelope size, camera throughput, or physical-device input.

use std::{fs, path::Path, time::Duration};

use crate::binary_qr;
use anyhow::{Context, Result, ensure};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use vizor_vault_protocol::{
    Error, MAX_QR_FRAME_BYTES,
    MAX_SIGNING_ROUND_REQUEST_CUMULATIVE_QR_COST as MAX_CUMULATIVE_QR_COST,
    MAX_SIGNING_ROUND_REQUEST_INGEST_ATTEMPTS as MAX_INGEST_ATTEMPTS,
    MAX_SIGNING_ROUND_REQUEST_UNIQUE_FRAGMENTS as MAX_UNIQUE_FRAGMENTS, Message, QrFrameEncoder,
    QrReassembler, ReceiveStatus,
};

use crate::native_immediate_corpus::{self, NativeImmediateCase};

const ATTEMPT_FRAGMENT_DATA_BYTES: usize = 200;
const CUMULATIVE_FRAGMENT_DATA_BYTES: usize = 1024;
const RECOVERY_FRAGMENT_DATA_BYTES: usize = 200;
const DECODED_FRAME_BYTES: usize = MAX_QR_FRAME_BYTES + 1;

struct AlternatingCarrier {
    frames: [zeroize::Zeroizing<Vec<u8>>; 2],
    source_parts: usize,
    accepted_attempts: usize,
    accepted_cost: usize,
    rejected_frame_index: usize,
}

struct Carriers {
    message: Message,
    canonical_payload: Vec<u8>,
    attempt: AlternatingCarrier,
    cumulative: AlternatingCarrier,
    conflict: [zeroize::Zeroizing<Vec<u8>>; 3],
    recovery: Vec<zeroize::Zeroizing<Vec<u8>>>,
    decoded_frame: zeroize::Zeroizing<Vec<u8>>,
}

fn carriers() -> Result<Carriers> {
    let source = NativeImmediateCase::TestnetSeventeen;
    let validated = native_immediate_corpus::validate_case(source)?;
    ensure!(
        validated.review.required_signatures.len() == 17,
        "producer fixture no longer requires 17 signatures"
    );
    let message = Message::decode_for_kind(
        vizor_vault_protocol::MessageKind::RoundRequest,
        source.request_bytes(),
    )?;
    ensure!(
        message.encode()? == source.request_bytes(),
        "producer request is not canonical"
    );
    let canonical_payload = source.request_bytes().to_vec();

    let (attempt_frames, attempt_source_parts) =
        first_two_primary(&message, ATTEMPT_FRAGMENT_DATA_BYTES)?;
    ensure!(
        alternating_cost(&attempt_frames, MAX_INGEST_ATTEMPTS)
            + vizor_vault_protocol::frame_cost(attempt_frames[MAX_INGEST_ATTEMPTS % 2].len())
            <= MAX_CUMULATIVE_QR_COST,
        "attempt carrier would hit the cumulative limit first"
    );
    let attempt_cost = alternating_cost(&attempt_frames, MAX_INGEST_ATTEMPTS);
    let attempt = AlternatingCarrier {
        frames: attempt_frames,
        source_parts: attempt_source_parts,
        accepted_attempts: MAX_INGEST_ATTEMPTS,
        accepted_cost: attempt_cost,
        rejected_frame_index: MAX_INGEST_ATTEMPTS % 2,
    };

    let (cumulative_frames, cumulative_source_parts) =
        first_two_primary(&message, CUMULATIVE_FRAGMENT_DATA_BYTES)?;
    let mut cumulative_attempts = 0;
    let mut cumulative_cost = 0;
    loop {
        let frame = &cumulative_frames[cumulative_attempts % 2];
        if cumulative_cost + vizor_vault_protocol::frame_cost(frame.len()) > MAX_CUMULATIVE_QR_COST
        {
            break;
        }
        cumulative_cost += vizor_vault_protocol::frame_cost(frame.len());
        cumulative_attempts += 1;
    }
    ensure!(
        cumulative_attempts < MAX_INGEST_ATTEMPTS,
        "cumulative carrier would hit the attempt limit first"
    );
    let cumulative = AlternatingCarrier {
        frames: cumulative_frames,
        source_parts: cumulative_source_parts,
        accepted_attempts: cumulative_attempts,
        accepted_cost: cumulative_cost,
        rejected_frame_index: cumulative_attempts % 2,
    };

    let recovery = primary_frames(&message, RECOVERY_FRAGMENT_DATA_BYTES)?;
    ensure!(
        recovery.len() == 105,
        "ordinary producer recovery no longer has 105 source parts"
    );
    // Completion occurs at K distinct indices, before the 512 unique-frame
    // guard can fire. Exercise a long duplicate stream and then a CRC-valid
    // conflicting repeat without synthesizing private decoder state.
    let conflict = [
        recovery[0].clone(),
        recovery[1].clone(),
        binary_qr::conflict(&recovery[0])?,
    ];
    let mut decoded_frame = zeroize::Zeroizing::new(vec![0xff; DECODED_FRAME_BYTES]);
    decoded_frame[..4].copy_from_slice(&[8, 1, 16, 4]);
    for frame in attempt
        .frames
        .iter()
        .chain(&cumulative.frames)
        .chain(&conflict)
        .chain(&recovery)
    {
        ensure!(
            frame.len() <= MAX_QR_FRAME_BYTES,
            "QR fixture frame exceeds the decoded-frame cap"
        );
        binary_qr::render(frame).context("QR fixture frame is not QR-renderable at level M")?;
    }

    Ok(Carriers {
        message,
        canonical_payload,
        attempt,
        cumulative,
        conflict,
        recovery,
        decoded_frame,
    })
}

fn primary_frames(
    message: &Message,
    fragment_data_bytes: usize,
) -> Result<Vec<zeroize::Zeroizing<Vec<u8>>>> {
    let body = binary_qr::body(QrFrameEncoder::new(message, fragment_data_bytes)?)?;
    binary_qr::originals(4, &body, body.len().div_ceil(fragment_data_bytes), 1)
}

fn first_two_primary(
    message: &Message,
    fragment_data_bytes: usize,
) -> Result<([zeroize::Zeroizing<Vec<u8>>; 2], usize)> {
    let frames = primary_frames(message, fragment_data_bytes)?;
    ensure!(
        frames.len() > 2,
        "budget carrier unexpectedly became single-part"
    );
    ensure!(
        frames[0] != frames[1],
        "primary carrier frames are not distinct"
    );
    Ok(([frames[0].clone(), frames[1].clone()], frames.len()))
}

fn alternating_cost(frames: &[zeroize::Zeroizing<Vec<u8>>; 2], attempts: usize) -> usize {
    (0..attempts)
        .map(|index| vizor_vault_protocol::frame_cost(frames[index % 2].len()))
        .sum()
}

pub fn write_fixtures(destination: &Path) -> Result<()> {
    let carriers = carriers()?;
    verify_carriers(&carriers)?;
    let source = NativeImmediateCase::TestnetSeventeen;
    let validated = native_immediate_corpus::validate_case(source)?;
    let expected_review =
        crate::spend_review::encode(&validated.review, validated.review_hash.as_bytes())?;

    fs::create_dir(destination).context("intake-budget fixture destination must be fresh")?;
    fs::write(destination.join("request.pb"), source.request_bytes())?;
    fs::write(destination.join("expected-review.json"), &expected_review)?;

    let recovery = json!({
        "schema": "seal.intake-budget-carrier.v1",
        "syntheticOnly": true,
        "id": "recovery-request",
        "producerDerived": true,
        "qrMRenderable": true,
        "fragmentDataBytes": RECOVERY_FRAGMENT_DATA_BYTES,
        "sourceParts": carriers.recovery.len(),
        "fragments": carriers.recovery,
        "schedule": (0..carriers.recovery.len()).collect::<Vec<_>>(),
    });
    let attempt = alternating_json(
        "ingest-attempt-limit",
        ATTEMPT_FRAGMENT_DATA_BYTES,
        &carriers.attempt,
        "IngestAttemptLimit",
    );
    let cumulative = alternating_json(
        "cumulative-byte-limit",
        CUMULATIVE_FRAGMENT_DATA_BYTES,
        &carriers.cumulative,
        "CumulativeByteLimit",
    );
    let conflict = json!({
        "schema": "seal.intake-budget-carrier.v1",
        "syntheticOnly": true,
        "id": "conflicting-shard",
        "producerDerived": true,
        "qrMRenderable": true,
        "fragmentDataBytes": RECOVERY_FRAGMENT_DATA_BYTES,
        "sourceParts": carriers.recovery.len(),
        "fragments": carriers.conflict,
        "schedule": conflict_schedule().chain([2]).collect::<Vec<_>>(),
        "acceptedUniqueFragments": 2,
        "rejectedFrameIndex": 2,
        "expectedError": "MixedSession",
        "causalConstruction": "Two alternating source shards and a conflicting copy with a correct frame CRC",
        "recovery": "../recovery-request/frames.json",
        "freshReassemblerRequired": true,
    });
    let decoded_frame = json!({
        "schema": "seal.intake-budget-carrier.v1",
        "syntheticOnly": true,
        "id": "decoded-frame-limit",
        "fragments": [carriers.decoded_frame],
        "schedule": [0],
        "sourceParts": null,
        "fragmentDataBytes": null,
        "decodedFrameBytes": DECODED_FRAME_BYTES,
        "expectedError": {"variant": "QrFrameTooLarge", "actual": DECODED_FRAME_BYTES},
        "cameraBound": true,
        "syntheticMalformedFrame": true,
        "qrMRenderable": false,
        "producerDerived": false,
        "recovery": "../recovery-request/frames.json",
        "freshReassemblerRequired": true,
    });

    let files = [
        ("recovery-request", recovery),
        ("ingest-attempt-limit", attempt),
        ("cumulative-byte-limit", cumulative),
        ("conflicting-shard", conflict),
        ("decoded-frame-limit", decoded_frame),
    ];
    let mut hashes = std::collections::BTreeMap::new();
    for (name, value) in files {
        let directory = destination.join(name);
        fs::create_dir(&directory)?;
        let bytes = serde_json::to_vec(&value)?;
        fs::write(directory.join("frames.json"), &bytes)?;
        hashes.insert(name, hex::encode(Sha256::digest(&bytes)));
    }

    let failure_cases = vec![
        failure_record(
            "ingest-attempt-limit",
            hashes["ingest-attempt-limit"].as_str(),
            "IngestAttemptLimit",
            carriers.attempt.accepted_attempts,
            carriers.attempt.accepted_cost,
            carriers.attempt.frames[carriers.attempt.rejected_frame_index].len(),
            2,
            Some(carriers.attempt.source_parts),
            Some(ATTEMPT_FRAGMENT_DATA_BYTES),
            true,
            true,
        ),
        failure_record(
            "cumulative-byte-limit",
            hashes["cumulative-byte-limit"].as_str(),
            "CumulativeByteLimit",
            carriers.cumulative.accepted_attempts,
            carriers.cumulative.accepted_cost,
            carriers.cumulative.frames[carriers.cumulative.rejected_frame_index].len(),
            2,
            Some(carriers.cumulative.source_parts),
            Some(CUMULATIVE_FRAGMENT_DATA_BYTES),
            true,
            true,
        ),
        failure_record(
            "conflicting-shard",
            hashes["conflicting-shard"].as_str(),
            "MixedSession",
            MAX_UNIQUE_FRAGMENTS,
            conflict_schedule()
                .map(|i| vizor_vault_protocol::frame_cost(carriers.conflict[i].len()))
                .sum(),
            carriers.conflict[2].len(),
            2,
            Some(carriers.recovery.len()),
            Some(RECOVERY_FRAGMENT_DATA_BYTES),
            true,
            true,
        ),
        failure_record(
            "decoded-frame-limit",
            hashes["decoded-frame-limit"].as_str(),
            "QrFrameTooLarge(1569)",
            0,
            0,
            DECODED_FRAME_BYTES,
            0,
            None,
            None,
            false,
            false,
        ),
    ];

    fs::write(
        destination.join("manifest.json"),
        serde_json::to_vec_pretty(&json!({
            "schema": "seal.intake-budget-fixtures.v1",
            "syntheticOnly": true,
            "sourceCase": source.label(),
                "sourceIndexSha256": native_immediate_corpus::index_sha256(),
            "requestBytes": source.request_bytes().len(),
            "requestSha256": hex::encode(Sha256::digest(source.request_bytes())),
            "expectedReviewSha256": hex::encode(Sha256::digest(&expected_review)),
            "requiredSignatures": validated.review.required_signatures.len(),
            "canonicalPayloadSha256": hex::encode(Sha256::digest(&carriers.canonical_payload)),
            "canonicalRequestRoundTrip": true,
            "decodedPayloadMatchesProducerRequest": true,
            "sameCanonicalRequestForEveryCarrier": true,
            "limits": {
                "decodedFrameBytes": MAX_QR_FRAME_BYTES,
                "uniqueFragments": MAX_UNIQUE_FRAGMENTS,
                "ingestAttempts": MAX_INGEST_ATTEMPTS,
                "cumulativeFrameCost": MAX_CUMULATIVE_QR_COST,
            },
            "failureCases": failure_cases,
            "recovery": {
                "id": "recovery-request",
                "frames": "recovery-request/frames.json",
                "framesSha256": hashes["recovery-request"],
                "freshReassembler": true,
                "sourceParts": 105,
                "fragmentDataBytes": RECOVERY_FRAGMENT_DATA_BYTES,
                "producerDerived": true,
                "qrMRenderable": true,
                "exactProducerRequest": true,
            },
            "scope": "host-only causal admission fixtures for decoded bytes, conflicting shards, ingest attempts, cumulative QR cost, and fresh recovery",
            "notEstablished": [
                "maximum-byte PCZT or envelope acceptance",
                "camera decode or throughput",
                "physical device or secure hardware support"
            ],
        }))?,
    )?;
    Ok(())
}

fn alternating_json(
    case: &str,
    fragment_data_bytes: usize,
    carrier: &AlternatingCarrier,
    expected_error: &str,
) -> Value {
    json!({
        "schema": "seal.intake-budget-carrier.v1",
        "syntheticOnly": true,
        "id": case,
        "producerDerived": true,
        "qrMRenderable": true,
        "fragmentDataBytes": fragment_data_bytes,
        "sourceParts": carrier.source_parts,
        "fragments": carrier.frames,
        "schedule": (0..=carrier.accepted_attempts).map(|index| index % 2).collect::<Vec<_>>(),
        "acceptedCumulativeCost": carrier.accepted_cost,
        "rejectedCumulativeCost": carrier.accepted_cost
            + vizor_vault_protocol::frame_cost(carrier.frames[carrier.rejected_frame_index].len()),
        "acceptedUniqueFragments": 2,
        "noConsecutiveDuplicateFrames": true,
        "expectedError": expected_error,
        "recovery": "../recovery-request/frames.json",
        "freshReassemblerRequired": true,
    })
}

#[allow(clippy::too_many_arguments)]
fn failure_record(
    id: &str,
    frames_sha256: &str,
    expected_error: &str,
    accepted_attempts: usize,
    accepted_cumulative_cost: usize,
    rejected_frame_bytes: usize,
    unique_before_rejection: usize,
    source_parts: Option<usize>,
    fragment_data_bytes: Option<usize>,
    producer_derived: bool,
    qr_m_renderable: bool,
) -> Value {
    json!({
        "id": id,
        "frames": format!("{id}/frames.json"),
        "framesSha256": frames_sha256,
        "expectedError": expected_error,
        "acceptedAttempts": accepted_attempts,
        "deliveredAttempts": accepted_attempts + 1,
        "acceptedCumulativeCost": accepted_cumulative_cost,
        "rejectedFrameBytes": rejected_frame_bytes,
        "uniqueBeforeRejection": unique_before_rejection,
        "sourceParts": source_parts,
        "fragmentDataBytes": fragment_data_bytes,
        "producerDerived": producer_derived,
        "qrMRenderable": qr_m_renderable,
    })
}

fn verify_carriers(carriers: &Carriers) -> Result<()> {
    verify_attempt_limit(&carriers.attempt)?;
    verify_recovery(
        &carriers.message,
        &carriers.canonical_payload,
        &carriers.recovery,
    )?;
    verify_cumulative_limit(&carriers.cumulative)?;
    verify_recovery(
        &carriers.message,
        &carriers.canonical_payload,
        &carriers.recovery,
    )?;
    verify_conflicting_shard(&carriers.conflict)?;
    verify_recovery(
        &carriers.message,
        &carriers.canonical_payload,
        &carriers.recovery,
    )?;
    let mut decoded = QrReassembler::new_for(vizor_vault_protocol::MessageKind::RoundRequest);
    ensure!(
        decoded.receive(&carriers.decoded_frame, Duration::ZERO)
            == Err(Error::QrFrameTooLarge(DECODED_FRAME_BYTES)),
        "decoded QR fixture did not hit its exact byte limit"
    );
    verify_recovery(
        &carriers.message,
        &carriers.canonical_payload,
        &carriers.recovery,
    )
}

fn verify_attempt_limit(carrier: &AlternatingCarrier) -> Result<()> {
    ensure!(
        carrier.accepted_attempts == MAX_INGEST_ATTEMPTS,
        "attempt carrier has the wrong accepted count"
    );
    let mut reassembler = QrReassembler::new_for(vizor_vault_protocol::MessageKind::RoundRequest);
    for attempt in 0..carrier.accepted_attempts {
        let result = reassembler.receive(&carrier.frames[attempt % 2], Duration::ZERO)?;
        ensure!(
            matches!(
                result,
                ReceiveStatus::Incomplete { .. } | ReceiveStatus::Duplicate { .. }
            ),
            "attempt carrier unexpectedly completed"
        );
    }
    ensure!(
        reassembler.receive(
            &carrier.frames[carrier.rejected_frame_index],
            Duration::ZERO
        ) == Err(Error::IngestAttemptLimit),
        "attempt carrier did not hit IngestAttemptLimit"
    );
    Ok(())
}

fn verify_cumulative_limit(carrier: &AlternatingCarrier) -> Result<()> {
    ensure!(
        carrier.accepted_cost <= MAX_CUMULATIVE_QR_COST
            && carrier.accepted_cost
                + vizor_vault_protocol::frame_cost(
                    carrier.frames[carrier.rejected_frame_index].len()
                )
                > MAX_CUMULATIVE_QR_COST,
        "cumulative carrier does not straddle the byte limit"
    );
    let mut reassembler = QrReassembler::new_for(vizor_vault_protocol::MessageKind::RoundRequest);
    for attempt in 0..carrier.accepted_attempts {
        let result = reassembler.receive(&carrier.frames[attempt % 2], Duration::ZERO)?;
        ensure!(
            matches!(
                result,
                ReceiveStatus::Incomplete { .. } | ReceiveStatus::Duplicate { .. }
            ),
            "cumulative carrier unexpectedly completed"
        );
    }
    ensure!(
        reassembler.receive(
            &carrier.frames[carrier.rejected_frame_index],
            Duration::ZERO
        ) == Err(Error::CumulativeByteLimit),
        "cumulative carrier did not hit CumulativeByteLimit"
    );
    Ok(())
}

fn conflict_schedule() -> impl Iterator<Item = usize> {
    (0..MAX_UNIQUE_FRAGMENTS).map(|i| i % 2)
}

fn verify_conflicting_shard(frames: &[zeroize::Zeroizing<Vec<u8>>; 3]) -> Result<()> {
    let mut reassembler = QrReassembler::new_for(vizor_vault_protocol::MessageKind::RoundRequest);
    for (index, slot) in conflict_schedule().enumerate() {
        let frame = &frames[slot];
        ensure!(
            matches!(
                reassembler.receive(frame, Duration::ZERO)?,
                ReceiveStatus::Incomplete { unique_fragments, expected_fragments: 105 } | ReceiveStatus::Duplicate { unique_fragments, expected_fragments: 105 }
                    if unique_fragments == (index + 1).min(2)
            ),
            "conflicting-shard carrier did not remain incomplete at accepted frame {}",
            index + 1
        );
    }
    ensure!(
        reassembler.receive(&frames[2], Duration::ZERO) == Err(Error::MixedSession),
        "conflicting-shard carrier did not hit MixedSession"
    );
    Ok(())
}

fn verify_recovery(
    message: &Message,
    payload: &[u8],
    frames: &[zeroize::Zeroizing<Vec<u8>>],
) -> Result<()> {
    let mut bounded = QrReassembler::new_for(vizor_vault_protocol::MessageKind::RoundRequest);
    for (index, frame) in frames.iter().enumerate() {
        let result = bounded.receive(frame, Duration::ZERO)?;
        if index + 1 == frames.len() {
            ensure!(
                matches!(result, ReceiveStatus::Complete(ref recovered) if recovered == message),
                "bounded recovery changed the producer request"
            );
        } else {
            ensure!(
                matches!(result, ReceiveStatus::Incomplete { .. }),
                "recovery completed before its final source part"
            );
        }
    }
    ensure!(
        message.encode()? == payload,
        "reconstructed message changed"
    );
    Ok(())
}

#[cfg(test)]
mod tests;
