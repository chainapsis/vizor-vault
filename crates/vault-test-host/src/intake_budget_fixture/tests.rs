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
