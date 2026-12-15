use vault_protocol::{
    MAX_ENVELOPE_BYTES, MAX_FRAGMENT_COUNT, MAX_SIGNING_ENVELOPE_BYTES,
    MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES, MAX_SIGNING_ROUND_MEMBERS,
    MAX_SIGNING_TOTAL_PCZT_BYTES, QR_SIGNING_BENCH, UNIFIED_SIGNING_QUALIFIED,
    pq_transparent::MAX_PQ_INPUTS,
};

#[test]
fn the_debug_target_alone_selects_the_exploratory_profile() {
    assert!(!std::hint::black_box(UNIFIED_SIGNING_QUALIFIED));
    assert_eq!((MAX_ENVELOPE_BYTES, MAX_FRAGMENT_COUNT), (71680, 128));
    let actual = (
        MAX_SIGNING_ENVELOPE_BYTES,
        MAX_SIGNING_TOTAL_PCZT_BYTES,
        MAX_SIGNING_ROUND_MEMBERS,
        MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES,
        MAX_PQ_INPUTS,
    );
    assert_eq!(
        actual,
        if QR_SIGNING_BENCH {
            (131072, 130843, 1683, 1896, 16)
        } else {
            (71680, 65536, 40, 96, 16)
        }
    );
}
