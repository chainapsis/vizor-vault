//! Fixed current-account bindings for the integrity-checked public round corpus.
use std::{fs, path::Path};

pub fn assert_current_round_bindings(
    case_path: &str,
    round: u32,
    actual: &serde_json::Value,
) -> serde_json::Value {
    let components = case_path.split('/').collect::<Vec<_>>();
    assert_eq!(components.len(), 2);
    assert!(matches!(components[0], "mainnet" | "testnet"));
    assert!(matches!(
        components[1],
        "base-ordinary-ironwood"
            | "base-independent-two-round"
            | "base-owned-transparent-two-round"
            | "nfkd-hidden-owned-transparent-two-round"
    ));
    assert!(round <= 1);
    let export = std::env::var_os("VAULT_CURRENT_ROUND_BINDING_OUTPUT");
    let root = export.as_ref().map_or_else(
        || {
            Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../../fixtures/current-signing-round-bindings")
        },
        std::path::PathBuf::from,
    );
    assert!(!root.is_symlink());
    let path = root.join(case_path).join(format!("{round:03}.json"));
    if export.is_some() && !path.exists() {
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        let mut bytes = serde_json::to_vec_pretty(actual).unwrap();
        bytes.push(b'\n');
        fs::write(&path, bytes).unwrap();
    }
    let expected: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
    assert_eq!(
        &expected, actual,
        "current round binding vector: {case_path}/{round}"
    );
    expected
}
