//! Run VAULT_WRITE_ADAPTER_CONTRACTS=1 cargo test -p vault-mobile --lib adapter_contract_matches
//! to regenerate the public review and response samples and the PQ content and signing review
//! field lists from the production adapters. The same variable with the `round_api::tests`
//! filter regenerates the independent native payment reviews and their manifest.

use std::{fs, path::Path};

pub(crate) fn check(name: &str, mut contract: serde_json::Value) {
    let path = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/hash-domains-v1/adapter-contracts")
        .join(name);
    assert_eq!(contract["public_fixture"], true);
    assert_eq!(contract["normalized_fields"], serde_json::json!([]));
    contract.sort_all_objects();
    let bytes = serde_json::to_vec_pretty(&contract).unwrap();
    check_file(&path, &bytes);
}

pub(crate) fn check_file(path: &Path, bytes: &[u8]) {
    let write = std::env::var("VAULT_WRITE_ADAPTER_CONTRACTS").as_deref() == Ok("1");
    assert!(
        matches_output(path, bytes, write),
        "missing or stale adapter contract output: {}",
        path.display()
    );
}

fn matches_output(path: &Path, bytes: &[u8], write: bool) -> bool {
    if write {
        fs::write(path, bytes).unwrap();
    }
    fs::read(path).is_ok_and(|actual| actual == bytes)
}

#[cfg(test)]
mod tests {
    use super::matches_output;

    #[test]
    fn stale_check_rejects_a_missing_or_mutated_output_until_regenerated() {
        let directory = std::env::temp_dir().join(format!(
            "vault-adapter-contract-stale-check-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir(&directory).unwrap();
        let path = directory.join("output.json");
        let live = br#"{"review_binding":"00"}"#;
        assert!(!matches_output(&path, live, false), "missing output passed");
        std::fs::write(&path, live).unwrap();
        assert!(matches_output(&path, live, false));
        for index in 0..live.len() {
            let mut mutated = live.to_vec();
            mutated[index] ^= 1;
            std::fs::write(&path, &mutated).unwrap();
            assert!(
                !matches_output(&path, live, false),
                "byte {index} flip passed"
            );
        }
        let mut longer = live.to_vec();
        longer.push(b'\n');
        std::fs::write(&path, &longer).unwrap();
        assert!(!matches_output(&path, live, false), "appended byte passed");
        assert!(
            matches_output(&path, live, true),
            "regeneration did not repair"
        );
        assert!(matches_output(&path, live, false));
        std::fs::remove_dir_all(&directory).unwrap();
    }
}
