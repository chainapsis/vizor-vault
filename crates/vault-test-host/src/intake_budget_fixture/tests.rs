use super::*;

#[test]
fn real_producer_carriers_hit_each_exact_budget_and_recover_fresh() {
    let carriers = carriers().unwrap();
    verify_carriers(&carriers).unwrap();
}

#[test]
fn matching_shards_do_not_advance_progress_and_conflicts_fail_closed() {
    let carriers = carriers().unwrap();
    assert_eq!(carriers.conflict.len(), MAX_UNIQUE_FRAGMENTS + 1);
    verify_conflicting_shard(&carriers.conflict).unwrap();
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
        "conflicting-shard/frames.json",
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
