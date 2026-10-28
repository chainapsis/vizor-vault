//! Reproducible host-only measurements for the public producer QR fixtures.
//!
//! This measures deterministic encoding, bounded reassembly and QR matrix
//! geometry. It is not physical-camera or phone-performance evidence.

use std::{env, fs, path::PathBuf, time::Duration};

use anyhow::{Context, Result, ensure};
use qrcode::{Color, EcLevel, QrCode};
use serde_json::{Value, json};
use sha2::{Digest as _, Sha256};
use vault_protocol::{Message, ReceiveStatus, UrFragmentEncoder, UrReassembler};

const FRAGMENT_DATA_SIZES: &[usize] = &[200, 400, 600, 800, 1024, 1280, 1536];
const FRAME_INTERVALS_MS: &[u64] = &[200, 150, 125, 100];
const MAX_EMITTED_PARTS: usize = 512;
const RASTER_CANDIDATES: &[usize] = &[600, 800, 1024];
const QUIET_ZONE_MODULES: usize = 4;
const MODULE_SCALE: usize = 4;

fn main() -> Result<()> {
    let mut args = env::args_os().skip(1);
    let request_path = PathBuf::from(args.next().context("missing request fixture path")?);
    let comparison_path = PathBuf::from(args.next().context("missing comparison fixture path")?);
    let output_path = args.next().map(PathBuf::from);
    ensure!(args.next().is_none(), "unexpected extra argument");

    let request_bytes =
        fs::read(&request_path).with_context(|| format!("read {}", request_path.display()))?;
    let comparison_bytes = fs::read(&comparison_path)
        .with_context(|| format!("read {}", comparison_path.display()))?;
    let request = decode_canonical(&request_bytes)?;
    let comparison = decode_canonical(&comparison_bytes)?;

    let mut configurations = Vec::new();
    for &fragment_data_bytes in FRAGMENT_DATA_SIZES {
        configurations.push(measure_configuration(
            &request,
            &comparison,
            fragment_data_bytes,
        )?);
    }

    let report = json!({
        "schema": "vizor.qr-resource-measurement.v1",
        "syntheticOnly": true,
        "hostOnly": true,
        "physicalCameraEvidence": false,
        "requestFixture": request_path,
        "comparisonFixture": comparison_path,
        "canonicalRequestBytes": request_bytes.len(),
        "canonicalRequestSha256": hex::encode(Sha256::digest(&request_bytes)),
        "comparisonRequestBytes": comparison_bytes.len(),
        "comparisonRequestSha256": hex::encode(Sha256::digest(&comparison_bytes)),
        "provedPcztBytesAreTransportInput": false,
        "frameIntervalsMs": FRAME_INTERVALS_MS,
        "rasterCandidateFragmentBytes": RASTER_CANDIDATES,
        "configurations": configurations,
    });
    let rendered = serde_json::to_vec_pretty(&report)?;
    if let Some(path) = output_path {
        let raster_root = path
            .parent()
            .context("measurement output has no parent directory")?
            .join("qr-resource-rasters");
        write_candidate_rasters(&raster_root, &request)?;
        fs::write(&path, &rendered).with_context(|| format!("write {}", path.display()))?;
    } else {
        println!("{}", String::from_utf8(rendered)?);
    }
    Ok(())
}

fn write_candidate_rasters(root: &std::path::Path, message: &Message) -> Result<()> {
    for &fragment_data_bytes in RASTER_CANDIDATES {
        let destination = root.join(fragment_data_bytes.to_string());
        fs::create_dir_all(&destination)?;
        let mut encoder = UrFragmentEncoder::new(message, fragment_data_bytes)?;
        let mut frames = Vec::with_capacity(encoder.fragment_count());
        for index in 0..encoder.fragment_count() {
            let fragment = encoder.next_fragment()?;
            let code = QrCode::with_error_correction_level(fragment.as_bytes(), EcLevel::M)?;
            fs::write(
                destination.join(format!("frame-{index:03}.pgm")),
                raster(&code),
            )?;
            frames.push(fragment);
        }
        fs::write(
            destination.join("frames.json"),
            serde_json::to_vec_pretty(&json!({
                "synthetic": true,
                "message": "SigningRequest",
                "maxFragmentDataBytes": fragment_data_bytes,
                "quietZoneModules": QUIET_ZONE_MODULES,
                "moduleScale": MODULE_SCALE,
                "frames": frames,
            }))?,
        )?;
    }
    Ok(())
}

fn raster(code: &QrCode) -> Vec<u8> {
    let qr_width = code.width();
    let raster_width = (qr_width + QUIET_ZONE_MODULES * 2) * MODULE_SCALE;
    let mut bytes = format!("P5\n{raster_width} {raster_width}\n255\n").into_bytes();
    bytes.resize(bytes.len() + raster_width * raster_width, 255);
    let offset = bytes.len() - raster_width * raster_width;
    for y in 0..qr_width {
        for x in 0..qr_width {
            let value = if code[(x, y)] == Color::Dark { 0 } else { 255 };
            let start_x = (x + QUIET_ZONE_MODULES) * MODULE_SCALE;
            let start_y = (y + QUIET_ZONE_MODULES) * MODULE_SCALE;
            for dy in 0..MODULE_SCALE {
                let row = offset + (start_y + dy) * raster_width + start_x;
                bytes[row..row + MODULE_SCALE].fill(value);
            }
        }
    }
    bytes
}

fn decode_canonical(bytes: &[u8]) -> Result<Message> {
    let message = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::SignRequest.as_str(),
        bytes,
    )
    .context("decode canonical fixture")?;
    ensure!(message.encode()? == bytes, "fixture is not canonical");
    Ok(message)
}

fn measure_configuration(
    message: &Message,
    comparison: &Message,
    fragment_data_bytes: usize,
) -> Result<Value> {
    let mut encoder = UrFragmentEncoder::new(message, fragment_data_bytes)?;
    let primary_count = encoder.fragment_count();
    let mut primary = Vec::with_capacity(primary_count);
    for _ in 0..primary_count {
        primary.push(encoder.next_fragment()?);
    }

    let qr = primary
        .iter()
        .map(|fragment| {
            QrCode::with_error_correction_level(fragment.as_bytes(), EcLevel::M)
                .map(|code| code.width())
        })
        .collect::<Result<Vec<_>, _>>();
    let qr_encodable = qr.is_ok();
    let (minimum_qr_modules, maximum_qr_modules) = match qr {
        Ok(widths) => (widths.iter().copied().min(), widths.iter().copied().max()),
        Err(_) => (None, None),
    };

    let ordered_attempts = receive_until_complete(primary.iter().cloned())?;
    let reverse_attempts = receive_until_complete(primary.iter().rev().cloned())?;

    let dropout_attempts = receive_with_primary_dropout(message, fragment_data_bytes)?;

    let bounded_fountain_qr = measure_bounded_fountain_qr(message, fragment_data_bytes)?;

    let duplicate_attempts = {
        let mut stream = Vec::with_capacity(primary.len() + 3);
        stream.extend(primary.iter().take(1).cloned());
        stream.extend(primary.iter().take(1).cloned());
        stream.extend(primary.iter().take(1).cloned());
        stream.extend(primary.iter().cloned());
        receive_until_complete(stream.into_iter())?
    };

    let truncation_rejected = {
        let mut truncated = primary[0].clone();
        truncated.pop();
        UrReassembler::new_for(vault_protocol::UrMessageType::SignRequest)
            .receive(&truncated, Duration::ZERO)
            .is_err()
    };

    let cross_session_rejected = {
        let mut other = UrFragmentEncoder::new(comparison, fragment_data_bytes)?;
        let mut decoder = UrReassembler::new_for(vault_protocol::UrMessageType::SignRequest);
        decoder.receive(&primary[0], Duration::ZERO)?;
        decoder
            .receive(&other.next_fragment()?, Duration::from_millis(1))
            .is_err()
    };

    let cycles = FRAME_INTERVALS_MS
        .iter()
        .map(|interval| {
            json!({
                "frameIntervalMs": interval,
                "primaryCycleMs": primary_count as u64 * interval,
            })
        })
        .collect::<Vec<_>>();

    Ok(json!({
        "fragmentDataBytes": fragment_data_bytes,
        "primaryParts": primary_count,
        "largestFragmentUtf8Bytes": primary.iter().map(String::len).max().unwrap_or(0),
        "smallestFragmentUtf8Bytes": primary.iter().map(String::len).min().unwrap_or(0),
        "qrEcLevel": "M",
        "qrEncodable": qr_encodable,
        "minimumQrModules": minimum_qr_modules,
        "maximumQrModules": maximum_qr_modules,
        "boundedFountainPartsChecked": MAX_EMITTED_PARTS,
        "boundedFountainQrEncodable": bounded_fountain_qr.encodable,
        "boundedFountainLargestFragmentUtf8Bytes": bounded_fountain_qr.largest_fragment,
        "boundedFountainMaximumQrModules": bounded_fountain_qr.maximum_modules,
        "firstUnrenderableSequence": bounded_fountain_qr.first_unrenderable_sequence,
        "orderedPrimaryAttempts": ordered_attempts,
        "reversedPrimaryAttempts": reverse_attempts,
        "dropEveryFifthPrimaryThenFountainAttempts": dropout_attempts,
        "duplicatePrefixAttempts": duplicate_attempts,
        "truncationRejected": truncation_rejected,
        "crossSessionRejected": cross_session_rejected,
        "displayCycles": cycles,
        "encoderStorageContract": "one emitted String at a time; caller need not retain prior fountain parts",
    }))
}

struct BoundedFountainQr {
    encodable: bool,
    largest_fragment: usize,
    maximum_modules: Option<usize>,
    first_unrenderable_sequence: Option<usize>,
}

fn measure_bounded_fountain_qr(
    message: &Message,
    fragment_data_bytes: usize,
) -> Result<BoundedFountainQr> {
    let mut encoder = UrFragmentEncoder::new(message, fragment_data_bytes)?;
    let mut largest_fragment = 0;
    let mut maximum_modules = None;
    for sequence in 1..=MAX_EMITTED_PARTS {
        let fragment = encoder.next_fragment()?;
        largest_fragment = largest_fragment.max(fragment.len());
        let Ok(code) = QrCode::with_error_correction_level(fragment.as_bytes(), EcLevel::M) else {
            return Ok(BoundedFountainQr {
                encodable: false,
                largest_fragment,
                maximum_modules,
                first_unrenderable_sequence: Some(sequence),
            });
        };
        maximum_modules = Some(maximum_modules.unwrap_or(0).max(code.width()));
    }
    Ok(BoundedFountainQr {
        encodable: true,
        largest_fragment,
        maximum_modules,
        first_unrenderable_sequence: None,
    })
}

fn receive_with_primary_dropout(message: &Message, fragment_data_bytes: usize) -> Result<usize> {
    let mut encoder = UrFragmentEncoder::new(message, fragment_data_bytes)?;
    let primary_count = encoder.fragment_count();
    let mut decoder = UrReassembler::new_for(vault_protocol::UrMessageType::SignRequest);
    let mut attempts = 0;
    for sequence in 0..MAX_EMITTED_PARTS {
        let fragment = encoder.next_fragment()?;
        if sequence < primary_count && sequence % 5 == 0 {
            continue;
        }
        attempts += 1;
        match decoder.receive(&fragment, Duration::from_millis(attempts as u64))? {
            ReceiveStatus::Complete(_) => return Ok(attempts),
            ReceiveStatus::Incomplete { .. } | ReceiveStatus::Duplicate { .. } => {}
        }
    }
    anyhow::bail!("dropout stream did not complete within the emitted-part bound")
}

fn receive_until_complete(fragments: impl Iterator<Item = String>) -> Result<usize> {
    let mut decoder = UrReassembler::new_for(vault_protocol::UrMessageType::SignRequest);
    for (index, fragment) in fragments.enumerate() {
        match decoder.receive(&fragment, Duration::from_millis(index as u64))? {
            ReceiveStatus::Complete(_) => return Ok(index + 1),
            ReceiveStatus::Incomplete { .. } | ReceiveStatus::Duplicate { .. } => {}
        }
    }
    anyhow::bail!("stream did not complete within the emitted-part bound")
}
