//! Checks retained public input bytes against the coordinated publication.
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::{fs, path::Path};

pub fn assert_published(relative: &str, bytes: &[u8]) {
    let workspace = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let publication: Value = serde_json::from_slice(
        &fs::read(workspace.join("fixtures/protocol-v1-publication.json")).unwrap(),
    )
    .unwrap();
    assert_eq!(publication["protocolNamespace"], "vv");
    let entry = publication["installedFiles"]
        .as_array()
        .unwrap()
        .iter()
        .find(|entry| entry["path"] == relative)
        .expect("published public fixture");
    assert_eq!(entry["bytes"], bytes.len());
    assert_eq!(entry["sha256"], format!("{:x}", Sha256::digest(bytes)));
}
