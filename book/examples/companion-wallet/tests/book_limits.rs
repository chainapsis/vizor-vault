//! Every number the book states. If one changes, this fails before a reader
//! copies an old value.

use vault_core::address_check::TRANSPARENT_SEARCH_LIMIT;
use vault_protocol as sdk;
use vault_protocol::{pq_keys, signing_limits};

#[test]
fn qr_frames() {
    assert_eq!(sdk::DEFAULT_FRAGMENT_DATA_BYTES, 800);
    assert_eq!(sdk::MAX_FRAGMENT_DATA_BYTES, 1_536);
    assert_eq!(sdk::MAX_QR_FRAME_BYTES, 1_568);
    assert_eq!(sdk::SESSION_TIMEOUT.as_secs(), 120);
    assert_eq!(sdk::frame_cost(100), 203);
    assert_eq!(sdk::MAX_CUMULATIVE_QR_COST, 524_288);
    assert_eq!(sdk::MAX_INGEST_ATTEMPTS, 512);
}

#[test]
fn requests() {
    assert_eq!(sdk::MAX_PCZT_BYTES, 65_536);
    assert_eq!(sdk::MAX_SIGNING_TOTAL_PCZT_BYTES, 130_843);
    assert_eq!(sdk::MAX_SIGNING_ENVELOPE_BYTES, 131_072);
    assert_eq!(sdk::MAX_SIGNING_ROUND_MEMBERS, 64);
    assert_eq!(sdk::MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS, 256);
    assert_eq!(sdk::MAX_SIGNING_ROUND_REQUEST_INGEST_ATTEMPTS, 1_024);
    assert_eq!(sdk::MAX_SIGNING_ROUND_REQUEST_CUMULATIVE_QR_COST, 1_572_864);
    assert_eq!(sdk::MAX_ACTION_SIGNATURES, 64);
    assert_eq!(sdk::MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES, 817);
    assert_eq!(signing_limits::MAX_ACTIONS_PER_POOL, 64);
    assert_eq!(signing_limits::MAX_TOTAL_ACTIONS, 128);
}

#[test]
fn responses() {
    assert_eq!(signing_limits::RESPONSE_FRAGMENT_BYTES, 882);
    assert_eq!(signing_limits::ORDINARY_RESPONSE.bytes, 57_570);
    assert_eq!(signing_limits::ORDINARY_RESPONSE.frames, 66);
    assert_eq!(signing_limits::PQ_RESPONSE.bytes, 131_072);
    assert_eq!(signing_limits::PQ_RESPONSE.frames, 149);
}

#[test]
fn accounts() {
    assert_eq!(sdk::MAX_ACCOUNT_BODY_BYTES, 2_048);
    assert_eq!(sdk::MAX_UFVK_BYTES, 1_024);
    assert_eq!(TRANSPARENT_SEARCH_LIMIT, 256);
}

#[test]
fn quantum_safe() {
    assert_eq!(pq_keys::ACCOUNT_QR_PQ_KEYS, 1);
    assert_eq!(pq_keys::MAX_PQ_KEYS, 10);
    assert_eq!(pq_keys::PQ_PUBLIC_KEY_BYTES, 40);
    assert_eq!(signing_limits::PQ_SIGNATURE_BYTES, 7_812);
    assert_eq!(signing_limits::MAX_PQ_INPUTS, 16);
    assert_eq!(signing_limits::MAX_PQ_TRANSPARENT_INPUTS, 20);
    assert_eq!(signing_limits::MAX_PQ_OUTPUTS, 16);
    assert_eq!(signing_limits::MAX_PQ_PCZT_BYTES, 8_192);
}
