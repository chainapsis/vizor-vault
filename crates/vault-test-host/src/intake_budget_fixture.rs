//! Host-only intake-budget carriers for one unchanged producer request.
//!
//! These fixtures exercise transport admission counters. They do not establish
//! a maximum PCZT or envelope size, camera throughput, or physical-device input.

use std::{fs, path::Path, time::Duration};

use anyhow::{Context, Result, ensure};
use qrcode::{EcLevel, QrCode};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use vault_protocol::{
    Error, MAX_CUMULATIVE_UR_BYTES, MAX_INGEST_ATTEMPTS, MAX_SEQUENCE_NUMBER, MAX_UNIQUE_FRAGMENTS,
    MAX_UR_FRAGMENT_BYTES, Message, ReceiveStatus, UR_TYPE, UrFragmentEncoder, UrReassembler,
};

use crate::native_immediate_corpus::{self, NativeImmediateCase};

const ATTEMPT_FRAGMENT_DATA_BYTES: usize = 200;
const CUMULATIVE_FRAGMENT_DATA_BYTES: usize = 1024;
const RECOVERY_FRAGMENT_DATA_BYTES: usize = 200;
const DECODED_ASCII_BYTES: usize = MAX_UR_FRAGMENT_BYTES + 1;
const OMITTED_UNIQUE_SOURCE_INDEX: usize = 0;

struct AlternatingCarrier {
    frames: [String; 2],
    source_parts: usize,
    accepted_attempts: usize,
    accepted_bytes: usize,
    rejected_frame_index: usize,
}

struct Carriers {
    message: Message,
    ur_payload: Vec<u8>,
    attempt: AlternatingCarrier,
    cumulative: AlternatingCarrier,
    unique: Vec<String>,
    recovery: Vec<String>,
    decoded_ascii: String,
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
    let ur_payload = canonical_bytes_wrapper(source.request_bytes())?;

    let (attempt_frames, attempt_source_parts) =
        first_two_primary(&message, ATTEMPT_FRAGMENT_DATA_BYTES)?;
    ensure!(
        alternating_bytes(&attempt_frames, MAX_INGEST_ATTEMPTS)
            + attempt_frames[MAX_INGEST_ATTEMPTS % 2].len()
            <= MAX_CUMULATIVE_UR_BYTES,
        "attempt carrier would hit the cumulative limit first"
    );
    let attempt_bytes = alternating_bytes(&attempt_frames, MAX_INGEST_ATTEMPTS);
    let attempt = AlternatingCarrier {
        frames: attempt_frames,
        source_parts: attempt_source_parts,
        accepted_attempts: MAX_INGEST_ATTEMPTS,
        accepted_bytes: attempt_bytes,
        rejected_frame_index: MAX_INGEST_ATTEMPTS % 2,
    };

    let (cumulative_frames, cumulative_source_parts) =
        first_two_primary(&message, CUMULATIVE_FRAGMENT_DATA_BYTES)?;
    let mut cumulative_attempts = 0;
    let mut cumulative_bytes = 0;
    loop {
        let frame = &cumulative_frames[cumulative_attempts % 2];
        if cumulative_bytes + frame.len() > MAX_CUMULATIVE_UR_BYTES {
            break;
        }
        cumulative_bytes += frame.len();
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
        accepted_bytes: cumulative_bytes,
        rejected_frame_index: cumulative_attempts % 2,
    };

    let recovery = primary_frames(&message, RECOVERY_FRAGMENT_DATA_BYTES)?;
    ensure!(
        recovery.len() == 104,
        "ordinary producer recovery no longer has 104 source parts"
    );
    let unique = non_completing_fountain_frames(&ur_payload, RECOVERY_FRAGMENT_DATA_BYTES)?;
    let decoded_ascii = "x".repeat(DECODED_ASCII_BYTES);

    for frame in attempt
        .frames
        .iter()
        .chain(&cumulative.frames)
        .chain(&unique)
        .chain(&recovery)
    {
        ensure!(
            frame.len() <= MAX_UR_FRAGMENT_BYTES,
            "UR fixture frame exceeds the decoded-text cap"
        );
        QrCode::with_error_correction_level(frame.as_bytes(), EcLevel::M)
            .context("UR fixture frame is not QR-renderable at level M")?;
    }

    Ok(Carriers {
        message,
        ur_payload,
        attempt,
        cumulative,
        unique,
        recovery,
        decoded_ascii,
    })
}

fn canonical_bytes_wrapper(envelope: &[u8]) -> Result<Vec<u8>> {
    let mut payload = Vec::with_capacity(envelope.len() + 5);
    match envelope.len() {
        0..=23 => payload.push(0x40 | envelope.len() as u8),
        24..=255 => payload.extend_from_slice(&[0x58, envelope.len() as u8]),
        256..=65_535 => {
            payload.push(0x59);
            payload.extend_from_slice(&(envelope.len() as u16).to_be_bytes());
        }
        _ => {
            let length = u32::try_from(envelope.len()).context("producer request is too large")?;
            payload.push(0x5a);
            payload.extend_from_slice(&length.to_be_bytes());
        }
    }
    payload.extend_from_slice(envelope);
    Ok(payload)
}

fn primary_frames(message: &Message, fragment_data_bytes: usize) -> Result<Vec<String>> {
    let mut encoder = UrFragmentEncoder::new(message, fragment_data_bytes)?;
    (0..encoder.fragment_count())
        .map(|_| encoder.next_fragment().map_err(Into::into))
        .collect()
}

fn first_two_primary(
    message: &Message,
    fragment_data_bytes: usize,
) -> Result<([String; 2], usize)> {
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

fn alternating_bytes(frames: &[String; 2], attempts: usize) -> usize {
    (0..attempts).map(|index| frames[index % 2].len()).sum()
}

fn non_completing_fountain_frames(
    payload: &[u8],
    fragment_data_bytes: usize,
) -> Result<Vec<String>> {
    let mut ur_encoder = ur::Encoder::new(payload, fragment_data_bytes, UR_TYPE)
        .map_err(|error| anyhow::anyhow!("create upstream UR encoder: {error:?}"))?;
    let mut fountain_encoder = ur::fountain::Encoder::new(payload, fragment_data_bytes)
        .map_err(|error| anyhow::anyhow!("create upstream fountain encoder: {error:?}"))?;
    ensure!(
        ur_encoder.fragment_count() == fountain_encoder.fragment_count(),
        "upstream encoders disagree on source-part count"
    );
    let expected_fragments = ur_encoder.fragment_count();
    ensure!(
        expected_fragments == 104,
        "unique-budget carrier no longer has 104 source parts"
    );

    let mut frames = Vec::with_capacity(MAX_UNIQUE_FRAGMENTS + 1);
    for sequence in 1..=MAX_SEQUENCE_NUMBER as usize {
        let frame = ur_encoder
            .next_part()
            .map_err(|error| anyhow::anyhow!("encode upstream UR part: {error:?}"))?;
        let part = fountain_encoder.next_part();
        ensure!(
            ur_encoder.current_index() == sequence
                && fountain_encoder.current_sequence() == sequence,
            "upstream encoders lost sequence alignment"
        );
        if !part.indexes().contains(&OMITTED_UNIQUE_SOURCE_INDEX) {
            frames.push(frame);
            if frames.len() == MAX_UNIQUE_FRAGMENTS + 1 {
                break;
            }
        }
    }
    ensure!(
        frames.len() == MAX_UNIQUE_FRAGMENTS + 1,
        "upstream fountain stream cannot causally exercise the unique-fragment limit"
    );
    ensure!(
        frames
            .iter()
            .map(String::as_str)
            .collect::<std::collections::HashSet<_>>()
            .len()
            == frames.len(),
        "unique-budget carrier contains duplicate UR text"
    );
    ensure!(
        frames.iter().map(String::len).sum::<usize>() < MAX_CUMULATIVE_UR_BYTES,
        "unique-budget carrier would hit the cumulative limit first"
    );
    ensure!(
        frames.len() < MAX_INGEST_ATTEMPTS,
        "unique-budget carrier would hit the attempt limit first"
    );
    Ok(frames)
}

pub fn write_fixtures(destination: &Path) -> Result<()> {
    let carriers = carriers()?;
    verify_carriers(&carriers)?;
    let source = NativeImmediateCase::TestnetSeventeen;
    let validated = native_immediate_corpus::validate_case(source)?;
    let expected_review =
        crate::schema2_review::encode(&validated.review, validated.review_hash.as_bytes())?;

    fs::create_dir(destination).context("intake-budget fixture destination must be fresh")?;
    fs::write(destination.join("request.cbor"), source.request_bytes())?;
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
    let unique = json!({
        "schema": "seal.intake-budget-carrier.v1",
        "syntheticOnly": true,
        "id": "unique-fragment-limit",
        "producerDerived": true,
        "qrMRenderable": true,
        "fragmentDataBytes": RECOVERY_FRAGMENT_DATA_BYTES,
        "sourceParts": carriers.recovery.len(),
        "fragments": carriers.unique,
        "schedule": (0..carriers.unique.len()).collect::<Vec<_>>(),
        "acceptedUniqueFragments": MAX_UNIQUE_FRAGMENTS,
        "rejectedFrameIndex": MAX_UNIQUE_FRAGMENTS,
        "expectedError": "UniqueFragmentLimit",
        "causalConstruction": {
            "upstreamEncoder": "keystone-ur 0.1.1",
            "unmodifiedFountainParts": true,
            "omittedSourceIndex": OMITTED_UNIQUE_SOURCE_INDEX,
            "completionPreventedWithoutStateMutation": true,
        },
        "recovery": "../recovery-request/frames.json",
        "freshReassemblerRequired": true,
    });
    let decoded_ascii = json!({
        "schema": "seal.intake-budget-carrier.v1",
        "syntheticOnly": true,
        "id": "decoded-ascii-limit",
        "fragments": [carriers.decoded_ascii],
        "schedule": [0],
        "sourceParts": null,
        "fragmentDataBytes": null,
        "decodedAsciiBytes": DECODED_ASCII_BYTES,
        "expectedError": {"variant": "UrFragmentTooLarge", "actual": DECODED_ASCII_BYTES},
        "cameraBound": true,
        "syntheticMalformedText": true,
        "qrMRenderable": false,
        "producerDerived": false,
        "recovery": "../recovery-request/frames.json",
        "freshReassemblerRequired": true,
    });

    let files = [
        ("recovery-request", recovery),
        ("ingest-attempt-limit", attempt),
        ("cumulative-byte-limit", cumulative),
        ("unique-fragment-limit", unique),
        ("decoded-ascii-limit", decoded_ascii),
    ];
    let mut hashes = std::collections::BTreeMap::new();
    for (name, value) in files {
        let directory = destination.join(name);
        fs::create_dir(&directory)?;
        let bytes = serde_json::to_vec_pretty(&value)?;
        fs::write(directory.join("frames.json"), &bytes)?;
        hashes.insert(name, hex::encode(Sha256::digest(&bytes)));
    }

    let failure_cases = vec![
        failure_record(
            "ingest-attempt-limit",
            hashes["ingest-attempt-limit"].as_str(),
            "IngestAttemptLimit",
            carriers.attempt.accepted_attempts,
            carriers.attempt.accepted_bytes,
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
            carriers.cumulative.accepted_bytes,
            carriers.cumulative.frames[carriers.cumulative.rejected_frame_index].len(),
            2,
            Some(carriers.cumulative.source_parts),
            Some(CUMULATIVE_FRAGMENT_DATA_BYTES),
            true,
            true,
        ),
        failure_record(
            "unique-fragment-limit",
            hashes["unique-fragment-limit"].as_str(),
            "UniqueFragmentLimit",
            MAX_UNIQUE_FRAGMENTS,
            carriers.unique[..MAX_UNIQUE_FRAGMENTS]
                .iter()
                .map(String::len)
                .sum(),
            carriers.unique[MAX_UNIQUE_FRAGMENTS].len(),
            MAX_UNIQUE_FRAGMENTS,
            Some(carriers.recovery.len()),
            Some(RECOVERY_FRAGMENT_DATA_BYTES),
            true,
            true,
        ),
        failure_record(
            "decoded-ascii-limit",
            hashes["decoded-ascii-limit"].as_str(),
            "UrFragmentTooLarge(4097)",
            0,
            0,
            DECODED_ASCII_BYTES,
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
            "sourceProducerCommit": native_immediate_corpus::PRODUCER_COMMIT,
            "sourceIndexSha256": native_immediate_corpus::INDEX_SHA256,
            "requestBytes": source.request_bytes().len(),
            "requestSha256": hex::encode(Sha256::digest(source.request_bytes())),
            "expectedReviewSha256": hex::encode(Sha256::digest(&expected_review)),
            "requiredSignatures": validated.review.required_signatures.len(),
            "urBytesPayloadSha256": hex::encode(Sha256::digest(&carriers.ur_payload)),
            "canonicalRequestRoundTrip": true,
            "upstreamUrPayloadMatchesProducerRequest": true,
            "sameCanonicalRequestForEveryUrCarrier": true,
            "limits": {
                "decodedAsciiBytes": MAX_UR_FRAGMENT_BYTES,
                "uniqueFragments": MAX_UNIQUE_FRAGMENTS,
                "ingestAttempts": MAX_INGEST_ATTEMPTS,
                "cumulativeUrBytes": MAX_CUMULATIVE_UR_BYTES,
            },
            "failureCases": failure_cases,
            "recovery": {
                "id": "recovery-request",
                "frames": "recovery-request/frames.json",
                "framesSha256": hashes["recovery-request"],
                "freshReassembler": true,
                "sourceParts": 104,
                "fragmentDataBytes": RECOVERY_FRAGMENT_DATA_BYTES,
                "producerDerived": true,
                "qrMRenderable": true,
                "exactProducerRequest": true,
            },
            "scope": "host-only causal admission fixtures for decoded text, unique fragments, ingest attempts, cumulative UR bytes, and fresh recovery",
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
        "acceptedCumulativeBytes": carrier.accepted_bytes,
        "rejectedCumulativeBytes": carrier.accepted_bytes
            + carrier.frames[carrier.rejected_frame_index].len(),
        "acceptedUniqueFragments": 2,
        "noConsecutiveDuplicateText": true,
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
    accepted_cumulative_bytes: usize,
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
        "acceptedCumulativeBytes": accepted_cumulative_bytes,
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
    verify_recovery(&carriers.message, &carriers.ur_payload, &carriers.recovery)?;
    verify_cumulative_limit(&carriers.cumulative)?;
    verify_recovery(&carriers.message, &carriers.ur_payload, &carriers.recovery)?;
    verify_unique_limit(&carriers.unique)?;
    verify_recovery(&carriers.message, &carriers.ur_payload, &carriers.recovery)?;
    let mut decoded = UrReassembler::new();
    ensure!(
        decoded.receive(&carriers.decoded_ascii, Duration::ZERO)
            == Err(Error::UrFragmentTooLarge(DECODED_ASCII_BYTES)),
        "decoded ASCII fixture did not hit its exact text limit"
    );
    verify_recovery(&carriers.message, &carriers.ur_payload, &carriers.recovery)
}

fn verify_attempt_limit(carrier: &AlternatingCarrier) -> Result<()> {
    ensure!(
        carrier.accepted_attempts == MAX_INGEST_ATTEMPTS,
        "attempt carrier has the wrong accepted count"
    );
    let mut reassembler = UrReassembler::new();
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
        carrier.accepted_bytes <= MAX_CUMULATIVE_UR_BYTES
            && carrier.accepted_bytes + carrier.frames[carrier.rejected_frame_index].len()
                > MAX_CUMULATIVE_UR_BYTES,
        "cumulative carrier does not straddle the byte limit"
    );
    let mut reassembler = UrReassembler::new();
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

fn verify_unique_limit(frames: &[String]) -> Result<()> {
    ensure!(
        frames.len() == MAX_UNIQUE_FRAGMENTS + 1,
        "unique carrier has the wrong frame count"
    );
    let mut reassembler = UrReassembler::new();
    for (index, frame) in frames[..MAX_UNIQUE_FRAGMENTS].iter().enumerate() {
        ensure!(
            matches!(
                reassembler.receive(frame, Duration::ZERO)?,
                ReceiveStatus::Incomplete { unique_fragments, expected_fragments: 104 }
                    if unique_fragments == index + 1
            ),
            "unique carrier did not remain incomplete at accepted frame {}",
            index + 1
        );
    }
    ensure!(
        reassembler.receive(&frames[MAX_UNIQUE_FRAGMENTS], Duration::ZERO)
            == Err(Error::UniqueFragmentLimit),
        "unique carrier did not hit UniqueFragmentLimit"
    );
    Ok(())
}

fn verify_recovery(message: &Message, payload: &[u8], frames: &[String]) -> Result<()> {
    let mut upstream = ur::Decoder::default();
    let mut bounded = UrReassembler::new();
    for (index, frame) in frames.iter().enumerate() {
        upstream
            .receive(frame)
            .map_err(|error| anyhow::anyhow!("upstream recovery decode: {error:?}"))?;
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
    ensure!(upstream.complete(), "upstream recovery did not complete");
    ensure!(
        upstream
            .message()
            .map_err(|error| anyhow::anyhow!("read upstream recovery: {error:?}"))?
            .as_deref()
            == Some(payload),
        "upstream recovery payload differs from the producer request wrapper"
    );
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn real_producer_carriers_hit_each_exact_budget_and_recover_fresh() {
        let carriers = carriers().unwrap();
        verify_carriers(&carriers).unwrap();
    }

    #[test]
    fn unique_budget_uses_real_unmodified_non_completing_fountain_parts() {
        let carriers = carriers().unwrap();
        assert_eq!(carriers.unique.len(), MAX_UNIQUE_FRAGMENTS + 1);
        verify_unique_limit(&carriers.unique).unwrap();
    }

    #[test]
    fn fixture_output_is_deterministic_and_never_replaces_a_destination() {
        let root = tempfile::tempdir().unwrap();
        let first = root.path().join("first");
        let second = root.path().join("second");
        write_fixtures(&first).unwrap();
        write_fixtures(&second).unwrap();
        for relative in [
            "manifest.json",
            "request.cbor",
            "expected-review.json",
            "recovery-request/frames.json",
            "ingest-attempt-limit/frames.json",
            "cumulative-byte-limit/frames.json",
            "unique-fragment-limit/frames.json",
            "decoded-ascii-limit/frames.json",
        ] {
            assert_eq!(
                fs::read(first.join(relative)).unwrap(),
                fs::read(second.join(relative)).unwrap(),
                "nondeterministic artifact: {relative}"
            );
        }
        let manifest = fs::read(first.join("manifest.json")).unwrap();
        assert!(write_fixtures(&first).is_err());
        assert_eq!(fs::read(first.join("manifest.json")).unwrap(), manifest);
    }
}
