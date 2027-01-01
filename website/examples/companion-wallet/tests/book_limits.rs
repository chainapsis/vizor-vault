//! Every number the guide states. If one changes, this fails before a reader
//! copies an old value.

use vizor_vault_core::{
    SupportedConsensusBranch as Upgrade, address_check::TRANSPARENT_SEARCH_LIMIT,
};
use vizor_vault_protocol as sdk;
use vizor_vault_protocol::{NetworkId, pq_keys, signing_limits};

#[test]
fn messages() {
    assert_eq!(sdk::MAX_ACCOUNT_BODY_BYTES, 2_048);
    assert_eq!(sdk::MAX_SIGNING_ENVELOPE_BYTES, 131_072);
    assert_eq!(signing_limits::ORDINARY_RESPONSE.bytes, 57_570);
    assert_eq!(signing_limits::PQ_RESPONSE.bytes, 131_072);
    assert_eq!(signing_limits::PQ_RESPONSE.frames, 149);
    assert_eq!(sdk::SESSION_TIMEOUT.as_secs(), 120);
    assert_eq!(signing_limits::RESPONSE_FRAGMENT_BYTES, 882);
    // The most data a request can carry at 420 bytes per QR code.
    assert_eq!(sdk::MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS * 420, 107_520);
}

#[test]
fn transactions() {
    assert_eq!(sdk::MAX_SIGNING_ROUND_MEMBERS, 64);
    assert_eq!(sdk::MAX_PCZT_BYTES, 65_536);
    assert_eq!(sdk::MAX_SIGNING_TOTAL_PCZT_BYTES, 130_843);
    assert_eq!(signing_limits::MAX_ACTIONS_PER_POOL, 64);
    assert_eq!(signing_limits::MAX_TOTAL_ACTIONS, 128);
    assert_eq!(signing_limits::MAX_REVIEW_ITEMS, 128);
    assert_eq!(sdk::MAX_ACTION_SIGNATURES, 64);
    assert_eq!(sdk::MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES, 817);
}

#[test]
fn expiry_heights() {
    let check = |upgrade: Upgrade, expiry| upgrade.validate_expiry(NetworkId::Testnet, expiry);
    assert!(check(Upgrade::Nu7, 0).is_ok() && check(Upgrade::Nu8, 0).is_err());
    for upgrade in [Upgrade::Nu7, Upgrade::Nu8] {
        assert!(check(upgrade, 1).is_err());
        assert!(check(upgrade, 499_999_999).is_ok());
    }
    assert!(check(Upgrade::Nu8, 500_000_000).is_err());
}

#[test]
fn addresses_and_post_quantum_keys() {
    assert_eq!(TRANSPARENT_SEARCH_LIMIT, 256);
    assert_eq!(pq_keys::ACCOUNT_QR_PQ_KEYS, 1);
    assert_eq!(signing_limits::PQ_SIGNATURE_BYTES, 7_812);
    assert_eq!(signing_limits::MAX_PQ_INPUTS, 16);
    assert_eq!(signing_limits::MAX_PQ_OUTPUTS, 16);
    assert_eq!(signing_limits::MAX_PQ_TRANSPARENT_INPUTS, 20);
    // The guide also states 6,390: this limit without two witnesses of 1,029 bytes.
    assert_eq!(signing_limits::MAX_PQ_PCZT_BYTES, 8_448);
}
