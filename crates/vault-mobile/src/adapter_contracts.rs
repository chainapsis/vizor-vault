//! Run VAULT_WRITE_ADAPTER_CONTRACTS=1 cargo test -p vault-mobile --lib adapter_contract_matches
//! to regenerate the public review and response samples and the PQ content, signing review
//! envelope and voting member field lists from the production adapters.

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
    if std::env::var("VAULT_WRITE_ADAPTER_CONTRACTS").as_deref() == Ok("1") {
        fs::write(path, bytes).unwrap();
    }
    assert!(
        fs::read(path).is_ok_and(|actual| actual == bytes),
        "missing or stale adapter contract output: {}",
        path.display()
    );
}
