//! Regenerate with VAULT_WRITE_RESPONSE_LIMITS_FIXTURE=1 cargo test -p vault-mobile
//! response_limits_fixture_matches_rust. Mobile builds need no JSON parser or file access.

use super::*;
use crate::spend_api::{PAYMENT_PURPOSE, PQ_PURPOSE, VOTING_PURPOSE};
use std::{collections::BTreeMap, fs, path::Path};
use vault_protocol::signing_limits as policy;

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

/// The limits Kotlin and Swift read, including the response selector's
/// constants. Flutter receives the whole platform table.
const NATIVE_LIMITS: [&str; 19] = [
    "maximumCoarserCycles",
    "maximumCycleFrames",
    "maximumEnvelopeBytes",
    "maximumFirstOfPair",
    "maximumFrames",
    "maximumMembers",
    "maximumMetadataBytes",
    "maximumResponseSlots",
    "maximumReviewBytes",
    "maximumSide",
    "ordinaryResponseBytes",
    "ordinaryResponseFrames",
    "pqResponseBytes",
    "pqResponseFrames",
    "repairSlotsPerFragment",
    "requestSourceParts",
    "requestUniqueFragments",
    "responseUniqueFragments",
    "votingUnitZat",
];

/// Only the iOS shared-spend tests read the response fragment size.
const SWIFT_LIMITS: [&str; 1] = ["responseFragmentBytes"];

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
    let review = serde_json::json!({
        "ordinaryResponseBytes": ordinary.bytes,
        "ordinaryResponseFrames": ordinary.frames,
        "pqResponseBytes": pq.bytes,
        "pqResponseFrames": pq.frames,
        "responseFragmentBytes": SPEND_RESPONSE_FRAGMENT_BYTES,
        "maximumFacts": policy::FACTS,
        "maximumAccountedReviewBytes": policy::ACCOUNTED_REVIEW_BYTES,
        "maximumSignatures": policy::SIGNATURES,
        "maximumPqInputs": policy::MAX_PQ_INPUTS,
        "maximumPqOutputs": policy::MAX_PQ_OUTPUTS,
        "maximumMemberJsonBytes": policy::MEMBER_JSON_BYTES,
        "maximumReviewCborBytes": policy::MAX_REVIEW_CBOR_BYTES,
        "maximumSignerPcztBytes": vault_protocol::MAX_PCZT_BYTES,
        "maximumActionsPerPool": policy::MAX_ACTIONS_PER_POOL,
        "maximumTotalActions": policy::MAX_TOTAL_ACTIONS,
        "maximumRequiredSignatures": vault_protocol::MAX_ACTION_SIGNATURES,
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
    // Only classified reviews use this table. Keep unclassified response
    // metadata on its separate structural ceilings. Unknown purposes fail closed.
    let mut kotlin = String::from(
        "\n    internal fun forReview(purpose: String?): Pair<Long, Long>? = when (purpose) {\n",
    );
    let mut swift = String::from(
        "\n  static func forReview(_ purpose: String) -> (bytes: Int, frames: Int)? {\n    switch purpose {\n",
    );
    let mut dart =
        String::from("\n  static (int, int) forReview(Object? purpose) => switch (purpose) {\n");
    for (purpose, family) in [
        (PAYMENT_PURPOSE, "ordinary"),
        (VOTING_PURPOSE, "ordinary"),
        (PQ_PURPOSE, "pq"),
    ] {
        let bytes = format!("{family}ResponseBytes");
        let frames = format!("{family}ResponseFrames");
        assert!(platform.contains_key(&bytes) && platform.contains_key(&frames));
        kotlin.push_str(&format!(
            "        \"{purpose}\" -> {bytes}.toLong() to {frames}.toLong()\n"
        ));
        swift.push_str(&format!(
            "    case \"{purpose}\": return ({bytes}, {frames})\n"
        ));
        dart.push_str(&format!("    '{purpose}' => ({bytes}, {frames}),\n"));
    }
    kotlin.push_str("        else -> null\n    }\n");
    swift.push_str("    default: return nil\n    }\n  }\n");
    dart.push_str("    _ => throw const FormatException(),\n  };\n");

    for key in NATIVE_LIMITS.iter().chain(&SWIFT_LIMITS) {
        assert!(platform.contains_key(*key), "unknown native limit {key}");
    }
    let swift_limits: Vec<&str> = NATIVE_LIMITS.iter().chain(&SWIFT_LIMITS).copied().collect();
    let all: Vec<&str> = platform.keys().map(String::as_str).collect();
    for (path, header, declaration, suffix, selector, keys) in [
        (
            "app/android/app/src/main/kotlin/com/keplr/vizor/vault/ResponseLimits.kt",
            "package com.keplr.vizor.vault\n\nobject ResponseLimits",
            "    const val",
            "",
            kotlin,
            NATIVE_LIMITS.as_slice(),
        ),
        (
            "app/ios/Runner/ResponseLimits.swift",
            "enum IOSSigningRoundLimits",
            "  static let",
            "",
            swift,
            swift_limits.as_slice(),
        ),
        (
            "app/lib/core/qr/response_limits.dart",
            "abstract final class ResponseLimits",
            "  static const",
            ";",
            dart,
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
        source.push_str(&selector);
        source.push_str("}\n");
        pin(path, &source);
    }
}
