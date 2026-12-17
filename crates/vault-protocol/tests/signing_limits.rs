use vault_protocol::{
    MAX_ENVELOPE_BYTES, MAX_FRAGMENT_COUNT, MAX_SIGNING_ENVELOPE_BYTES,
    MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES, MAX_SIGNING_ROUND_MEMBERS,
    MAX_SIGNING_TOTAL_PCZT_BYTES, pq_transparent::MAX_PQ_INPUTS,
};

#[test]
fn ordinary_signing_stays_within_product_limits() {
    assert_eq!((MAX_ENVELOPE_BYTES, MAX_FRAGMENT_COUNT), (71680, 128));
    let actual = (
        MAX_SIGNING_ENVELOPE_BYTES,
        MAX_SIGNING_TOTAL_PCZT_BYTES,
        MAX_SIGNING_ROUND_MEMBERS,
        MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES,
        MAX_PQ_INPUTS,
    );
    // Members and signatures equal the measured device maxima; the response
    // ceiling is the widest encoding those counts admit.
    assert_eq!(actual, (131_072, 130_843, 64, 817, 16));
    let response = vault_protocol::signing_limits::ORDINARY_RESPONSE;
    assert_eq!((response.bytes, response.frames), (57_570, 96));
}

#[test]
fn pq_uses_the_same_transport_and_its_own_response_budget() {
    use vault_protocol::signing_limits as limits;
    assert_eq!((MAX_PQ_INPUTS, limits::MAX_PQ_OUTPUTS), (16, 16));
    assert_eq!(limits::RESPONSE_FRAGMENT_BYTES, 600);
    assert_eq!(limits::PQ_ENVELOPE_BYTES, 131_072);
    assert_eq!(limits::PQ_SOURCE_PARTS, 256);
    assert_eq!(limits::PQ_UNIQUE_FRAGMENTS, 512);
    assert_eq!(limits::PQ_INGEST_ATTEMPTS, 1_024);
    assert_eq!(limits::PQ_CUMULATIVE_UR_BYTES, 1_572_864);
    let response = limits::PQ_RESPONSE;
    assert_eq!((response.bytes, response.frames), (131_072, 219));
}
