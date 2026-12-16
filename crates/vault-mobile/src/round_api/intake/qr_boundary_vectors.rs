use super::*;

#[test]
fn shared_combined_pczt_and_child_vectors_keep_resource_status() {
    let fixture = std::fs::read_to_string(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../fixtures/hash-domains-v1/qr-independent-request-boundaries.tsv"
    ))
    .unwrap();
    let mut checked = 0;
    for line in fixture.lines().filter(|line| !line.starts_with('#')) {
        let fields: Vec<_> = line.split('\t').collect();
        assert_eq!(fields.len(), 7);
        if !matches!(fields[1], "combined_pczt" | "children") {
            continue;
        }
        let body = hex::decode(fields[6]).unwrap();
        let result = SigningRoundRequest::decode(&body);
        if fields[4] == "complete" {
            assert!(result.is_ok(), "{}", fields[0]);
        } else {
            assert_eq!(fields[4], "resource_limit");
            assert_eq!(
                map_receive("ur:vv-round-request/", result.unwrap_err()),
                VaultNativeStatus::ResourceLimit,
                "{}",
                fields[0]
            );
        }
        checked += 1;
    }
    assert_eq!(checked, 4);
}
