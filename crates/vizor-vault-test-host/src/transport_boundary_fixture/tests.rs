use super::*;

#[test]
fn real_producer_request_reaches_source_limit_and_one_over_resets_before_retry() {
    let carriers = carriers().unwrap();
    assert_eq!(carriers.at_limit.len(), 256);
    assert_eq!(carriers.over_limit.len(), 257);
    // 66,025 independent request bytes, with 800-byte source parts.
    assert_eq!(carriers.ordinary_cycle.len(), 83);
    verify_carriers(&carriers).unwrap();
}

#[test]
fn writing_boundary_fixtures_never_replaces_an_existing_destination() {
    let root = tempfile::tempdir().unwrap();
    let destination = root.path().join("fixture");
    write_fixtures(&destination).unwrap();
    let manifest = fs::read(destination.join("manifest.json")).unwrap();
    assert!(write_fixtures(&destination).is_err());
    assert_eq!(
        fs::read(destination.join("manifest.json")).unwrap(),
        manifest
    );
}
