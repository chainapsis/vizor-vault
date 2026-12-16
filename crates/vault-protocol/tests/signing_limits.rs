use vault_protocol::{
    MAX_ENVELOPE_BYTES, MAX_FRAGMENT_COUNT, MAX_SIGNING_ENVELOPE_BYTES,
    MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES, MAX_SIGNING_ROUND_MEMBERS,
    MAX_SIGNING_TOTAL_PCZT_BYTES, UNIFIED_SIGNING_QUALIFIED, pq_transparent::MAX_PQ_INPUTS,
};

#[test]
fn ordinary_signing_stays_within_product_limits() {
    assert!(!std::hint::black_box(UNIFIED_SIGNING_QUALIFIED));
    assert_eq!((MAX_ENVELOPE_BYTES, MAX_FRAGMENT_COUNT), (71680, 128));
    let actual = (
        MAX_SIGNING_ENVELOPE_BYTES,
        MAX_SIGNING_TOTAL_PCZT_BYTES,
        MAX_SIGNING_ROUND_MEMBERS,
        MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES,
        MAX_PQ_INPUTS,
    );
    assert_eq!(actual, (71_680, 65_536, 40, 96, 3));
    let response = vault_protocol::signing_limits::ORDINARY_RESPONSE;
    assert_eq!((response.bytes, response.frames), (12_800, 32));
}

#[test]
fn pq_stays_within_product_limits_until_device_qualification() {
    use vault_protocol::signing_limits as limits;
    assert_eq!((MAX_PQ_INPUTS, limits::MAX_PQ_OUTPUTS), (3, 16));
    assert_eq!(limits::RESPONSE_FRAGMENT_BYTES, 600);
    assert_eq!(limits::PQ_ENVELOPE_BYTES, 71_680);
    assert_eq!(limits::PQ_SOURCE_PARTS, 128);
    assert_eq!(limits::PQ_UNIQUE_FRAGMENTS, 256);
    assert_eq!(limits::PQ_INGEST_ATTEMPTS, 512);
    assert_eq!(limits::PQ_CUMULATIVE_UR_BYTES, 524_288);
    let response = limits::PQ_RESPONSE;
    assert_eq!((response.bytes, response.frames), (24_000, 40));
}
