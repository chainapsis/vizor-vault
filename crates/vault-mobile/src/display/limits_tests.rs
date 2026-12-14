//! Regenerate with VAULT_WRITE_RESPONSE_LIMITS_FIXTURE=1 cargo test -p vault-mobile
//! response_limits_fixture_matches_rust. Mobile builds need no JSON parser or file access.

use super::*;
use std::{collections::BTreeMap, fs, path::Path};

fn pin(path: &str, expected: &str) -> String {
    let file = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../..")
        .join(path);
    if std::env::var_os("VAULT_WRITE_RESPONSE_LIMITS_FIXTURE").is_some() {
        fs::write(&file, expected).unwrap();
    }
    let actual = fs::read_to_string(file).unwrap();
    assert_eq!(actual, expected, "stale {path}");
    actual
}

#[test]
fn response_limits_fixture_matches_rust() {
    let ordinary = SIGNING_ROUND_RESPONSE_LIMIT;
    let pq = PQ_TRANSPARENT_RESPONSE_LIMIT;
    // Measure the shape bounds over every admitted size. A single coarser cycle
    // can be longer than the first of a pair (e.g. a three-signature response).
    let mut first_of_pair = 0;
    let mut slots_per_fragment = 0;
    for bytes in 1..=ordinary.bytes.max(pq.bytes) {
        let schedule = ResponseSchedule::new(bytes).unwrap();
        let originals = schedule.primary + schedule.coarser_frame_counts().sum::<usize>();
        assert!(originals + schedule.repair_frames <= vault_protocol::MAX_SIGNING_RESPONSE_SLOTS);
        assert!(
            originals + schedule.repair_budget
                <= vault_protocol::MAX_SIGNING_RESPONSE_UNIQUE_FRAGMENTS
        );
        if schedule.coarser_len == 2 {
            first_of_pair = first_of_pair.max(schedule.coarser[0].1);
        }
        if schedule.repair_budget > 0 {
            slots_per_fragment = slots_per_fragment.max(
                schedule
                    .repair_frame_count()
                    .div_ceil(schedule.repair_budget),
            );
        } else {
            assert_eq!(schedule.repair_frame_count(), 0);
        }
    }
    let mut limits = serde_json::json!({
        "ordinary": {"frames": ordinary.frames, "bytes": ordinary.bytes},
        "pq": {"frames": pq.frames, "bytes": pq.bytes},
        "coarserPieceBytes": COARSER_PIECE_BYTES,
        "platform": {
            "maximumFrames": ordinary.frames.max(pq.frames),
            "maximumMembers": vault_protocol::MAX_SIGNING_ROUND_MEMBERS,
            "maximumSide": MAX_SIDE,
            "maximumEnvelopeBytes": vault_protocol::MAX_SIGNING_ENVELOPE_BYTES,
            "maximumMetadataBytes": MAX_RESPONSE_METADATA_BYTES,
            "maximumReviewBytes": crate::MAX_OUTPUT_BYTES,
            "requestSourceParts": vault_protocol::MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS,
            "requestUniqueFragments": vault_protocol::MAX_SIGNING_ROUND_REQUEST_UNIQUE_FRAGMENTS,
            "maximumPlaybackFrames": MAX_PLAYBACK_FRAMES,
            "maximumResponseSlots": vault_protocol::MAX_SIGNING_RESPONSE_SLOTS,
            "maximumCycleFrames": vault_protocol::MAX_FRAGMENT_COUNT,
            "maximumCoarserCycles": COARSER_PIECE_BYTES.len(),
            "maximumFirstOfPair": first_of_pair,
            "maximumSequenceNumber": vault_protocol::MAX_SEQUENCE_NUMBER,
            "responseUniqueFragments": vault_protocol::MAX_SIGNING_RESPONSE_UNIQUE_FRAGMENTS,
            "repairSlotsPerFragment": slots_per_fragment,
        }
    });
    // Keep the same bytes when another crate enables serde_json's preserve_order.
    limits.sort_all_objects();
    let json = pin(
        "fixtures/mobile/response-limits.json",
        &(serde_json::to_string_pretty(&limits).unwrap() + "\n"),
    );
    let fixture: serde_json::Value = serde_json::from_str(&json).unwrap();
    let platform: BTreeMap<String, usize> =
        serde_json::from_value(fixture["platform"].clone()).unwrap();
    for (path, header, declaration, suffix) in [
        (
            "app/android/app/src/main/kotlin/com/keplr/vizor/vault/ResponseLimits.kt",
            "package com.keplr.vizor.vault\n\nobject ResponseLimits",
            "    const val",
            "",
        ),
        (
            "app/ios/Runner/ResponseLimits.swift",
            "enum IOSSigningRoundLimits",
            "  static let",
            "",
        ),
        (
            "app/lib/core/qr/response_limits.dart",
            "abstract final class ResponseLimits",
            "  static const",
            ";",
        ),
    ] {
        let mut source = format!(
            "// Generated from fixtures/mobile/response-limits.json by response_limits_fixture_matches_rust.\n{header} {{\n"
        );
        for (key, value) in &platform {
            source.push_str(&format!("{declaration} {key} = {value}{suffix}\n"));
        }
        source.push_str("}\n");
        pin(path, &source);
    }
}
