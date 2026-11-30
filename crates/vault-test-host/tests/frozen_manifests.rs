use std::{fs, path::PathBuf};

use vault_test_host::fixture::{effect_hash, sha256};

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../..")
}

#[test]
fn copied_vizor_baseline_lock_matches_frozen_manifest() {
    let root = root();
    let manifest: serde_json::Value =
        serde_json::from_slice(&fs::read(root.join("fixtures/baseline/manifest.json")).unwrap())
            .unwrap();
    let lock = fs::read(root.join("fixtures/baseline/Cargo.lock")).unwrap();
    assert_eq!(
        hex::encode(sha256(&lock)),
        manifest["copied_lockfile_sha256"].as_str().unwrap()
    );
    assert_eq!(
        manifest["source_commit"].as_str().unwrap(),
        "d7279650cfde8fbb20c820193b40d56bdc7037d0"
    );
    let packages = manifest["packages"].as_array().unwrap();
    assert!(packages.iter().any(|package| {
        package["name"] == "zakura-pczt"
            && package["version"] == "0.1.0-rc4"
            && package["published_source_revision"] == "f94186c7153ba14af6f9ce21898942c2c788d611"
    }));
    assert!(packages.iter().any(|package| {
        package["name"] == "zakura-orchard"
            && package["version"] == "2.0.0"
            && package["published_source_revision"] == "57f208e5f888bc3c63b08ca385da6f317984191a"
    }));
}

#[test]
fn ordinary_send_manifest_commits_to_frozen_raw_pczt_bytes() {
    let directory = root().join("fixtures/ordinary-send");
    let manifest: serde_json::Value =
        serde_json::from_slice(&fs::read(directory.join("manifest.json")).unwrap()).unwrap();
    for (name, entry) in manifest["artifacts"].as_object().unwrap() {
        let bytes = fs::read(directory.join(name)).unwrap();
        assert_eq!(bytes.len() as u64, entry["bytes"].as_u64().unwrap());
        assert_eq!(
            hex::encode(sha256(&bytes)),
            entry["sha256"].as_str().unwrap()
        );
    }
    let proven = fs::read(directory.join("proven.pczt")).unwrap();
    assert_eq!(
        hex::encode(effect_hash(&proven).unwrap()),
        manifest["effect_hash"].as_str().unwrap()
    );
}
