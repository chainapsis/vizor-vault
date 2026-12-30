//! Regenerate with VAULT_WRITE_RESPONSE_LIMITS_FIXTURE=1 cargo test -p vizor-vault-mobile
//! response_limits_fixture_matches_rust. Mobile builds need no JSON parser or file access.

use super::*;
use std::{collections::BTreeMap, fs, path::Path};
use vizor_vault_protocol::signing_limits as policy;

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

/// Flutter reads the full table. Kotlin and Swift pin only what they or their tests read.
const KOTLIN_LIMITS: [&str; 10] = [
    "maximumEnvelopeBytes",
    "maximumFrames",
    "maximumMembers",
    "maximumMetadataBytes",
    "maximumReviewBytes",
    "maximumSide",
    "requestSourceParts",
    "requestUniqueFragments",
    "responseFragmentBytes",
    "votingUnitZat",
];
const SWIFT_LIMITS: [&str; 6] = [
    "maximumFrames",
    "maximumResponseBytes",
    "maximumReviewBytes",
    "requestSourceParts",
    "responseFragmentBytes",
    "votingUnitZat",
];

#[test]
fn response_limits_fixture_matches_rust() {
    let ordinary = SIGNING_ROUND_RESPONSE_LIMIT;
    let pq = BONSAI_RESPONSE_LIMIT;
    let slots_per_fragment = 1;
    for bytes in 1..=ordinary.bytes.max(pq.bytes) {
        let schedule = ResponseSchedule::new(bytes).unwrap();
        let slots =
            schedule.primary + schedule.repair_frame_count() + 2 * schedule.coarse.unwrap_or(0);
        assert!(slots <= vizor_vault_protocol::MAX_SIGNING_RESPONSE_SLOTS);
        assert!(slots <= vizor_vault_protocol::MAX_SIGNING_RESPONSE_UNIQUE_FRAGMENTS);
        assert!(schedule.slot(slots - 1).is_some());
        assert!(schedule.slot(slots).is_none());
    }
    let review = serde_json::json!({
        "maximumResponseBytes": ordinary.bytes.max(pq.bytes),
        "responseFragmentBytes": SPEND_RESPONSE_FRAGMENT_BYTES,
        "maximumFacts": policy::FACTS,
        "maximumAccountedReviewBytes": policy::ACCOUNTED_REVIEW_BYTES,
        "maximumSignatures": policy::SIGNATURES,
        "maximumPqInputs": policy::MAX_PQ_INPUTS,
        "maximumPqOutputs": policy::MAX_PQ_OUTPUTS,
        "maximumMemberJsonBytes": policy::MEMBER_JSON_BYTES,
        "maximumReviewProtobufBytes": policy::MAX_REVIEW_PROTOBUF_BYTES,
        "maximumSignerPcztBytes": vizor_vault_protocol::MAX_PCZT_BYTES,
        "maximumActionsPerPool": policy::MAX_ACTIONS_PER_POOL,
        "maximumTotalActions": policy::MAX_TOTAL_ACTIONS,
        "maximumRequiredSignatures": vizor_vault_protocol::MAX_ACTION_SIGNATURES,
        "maximumReviewItems": policy::MAX_REVIEW_ITEMS,
        "maximumReviewAddressBytes": policy::MAX_REVIEW_ADDRESS_BYTES,
        "maximumIntermediates": policy::MAX_INTERMEDIATES,
        "maximumRoundNameBytes": policy::MAX_ROUND_NAME_BYTES,
        "maximumRoundAddressBytes": policy::MAX_ROUND_ADDRESS_BYTES,
        "maximumMoney": policy::MAX_MONEY,
        "maximumBallots": policy::MAX_VOTING_BALLOTS,
        "votingUnitZat": policy::BALLOT_DIVISOR,
    });
    let mut limits = serde_json::json!({
        "coarserPieceBytes": COARSER_PIECE_BYTES,
        "platform": {
            "maximumFrames": ordinary.frames.max(pq.frames),
            "maximumMembers": vizor_vault_protocol::MAX_SIGNING_ROUND_MEMBERS,
            "maximumSide": MAX_SIDE,
            "maximumEnvelopeBytes": vizor_vault_protocol::MAX_SIGNING_ENVELOPE_BYTES,
            "maximumMetadataBytes": MAX_RESPONSE_METADATA_BYTES,
            "maximumReviewBytes": crate::MAX_OUTPUT_BYTES,
            "requestSourceParts": vizor_vault_protocol::MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS,
            "requestUniqueFragments": vizor_vault_protocol::MAX_SIGNING_ROUND_REQUEST_UNIQUE_FRAGMENTS,
            "maximumPlaybackFrames": MAX_PLAYBACK_FRAMES,
            "maximumResponseSlots": vizor_vault_protocol::MAX_SIGNING_RESPONSE_SLOTS,
            "maximumCycleFrames": vizor_vault_protocol::MAX_FRAGMENT_COUNT,
            "maximumCoarserCycles": COARSER_PIECE_BYTES.len(),
            "maximumSequenceNumber": vizor_vault_protocol::MAX_SEQUENCE_NUMBER,
            "responseUniqueFragments": vizor_vault_protocol::MAX_SIGNING_RESPONSE_UNIQUE_FRAGMENTS,
            "repairSlotsPerFragment": slots_per_fragment,
        }
    });
    let platform = limits["platform"].as_object_mut().unwrap();
    for (key, value) in review.as_object().unwrap() {
        assert!(platform.insert(key.clone(), value.clone()).is_none());
    }
    // Keep the same bytes when another crate enables serde_json's preserve_order.
    limits.sort_all_objects();
    let json = pin(
        "fixtures/mobile/response-limits.json",
        &(serde_json::to_string_pretty(&limits).unwrap() + "\n"),
    );
    let fixture: serde_json::Value = serde_json::from_str(&json).unwrap();
    let platform: BTreeMap<String, u64> =
        serde_json::from_value(fixture["platform"].clone()).unwrap();
    for key in KOTLIN_LIMITS.iter().chain(&SWIFT_LIMITS) {
        assert!(platform.contains_key(*key), "unknown native limit {key}");
    }
    let all: Vec<&str> = platform.keys().map(String::as_str).collect();
    for (path, header, declaration, suffix, keys) in [
        (
            "app/android/app/src/main/kotlin/com/keplr/vizor/vault/ResponseLimits.kt",
            "package com.keplr.vizor.vault\n\nobject ResponseLimits",
            "    const val",
            "",
            KOTLIN_LIMITS.as_slice(),
        ),
        (
            "app/ios/Runner/ResponseLimits.swift",
            "enum IOSSigningRoundLimits",
            "  static let",
            "",
            SWIFT_LIMITS.as_slice(),
        ),
        (
            "app/lib/core/qr/response_limits.dart",
            "abstract final class ResponseLimits",
            "  static const",
            ";",
            all.as_slice(),
        ),
    ] {
        let mut source = format!(
            "// Generated from fixtures/mobile/response-limits.json by response_limits_fixture_matches_rust.\n{header} {{\n"
        );
        for (key, value) in platform
            .iter()
            .filter(|(key, _)| keys.contains(&key.as_str()))
        {
            source.push_str(&format!("{declaration} {key} = {value}{suffix}\n"));
        }
        source.push_str("}\n");
        pin(path, &source);
    }
}
