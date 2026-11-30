use std::{
    fs,
    path::{Path, PathBuf},
};

use pczt::Pczt;
use vault_protocol::{Message, UrMessageType, logical_manifest::LogicalSigningManifest};

fn workspace() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../..")
}

fn collect(root: &Path, extension: &str, out: &mut Vec<PathBuf>) {
    for entry in fs::read_dir(root).expect("public fixture directory") {
        let entry = entry.unwrap();
        if entry.file_type().unwrap().is_dir() {
            collect(&entry.path(), extension, out);
        } else if entry.path().extension().and_then(|value| value.to_str()) == Some(extension) {
            out.push(entry.path());
        }
    }
}

#[test]
fn every_pinned_original_and_signer_pczt_keeps_exact_serialized_bytes() {
    let root = workspace();
    let mut paths = Vec::new();
    for directory in [
        "fixtures",
        "app/test/fixtures",
        "crates/vault-core/tests/fixtures",
        "crates/vault-mobile/tests/fixtures",
        "crates/vault-mobile/test-fixtures",
    ] {
        collect(&root.join(directory), "pczt", &mut paths);
    }
    paths.sort();
    // Preserve the exact pre-upgrade corpus count instead of relabelling new
    // Sapling vectors as historical dependency-transition evidence.
    let new_vectors = [
        root.join("fixtures/sapling-owned-migration"),
        root.join("fixtures/sapling-self-only"),
    ];
    let current_count = paths
        .iter()
        .filter(|path| {
            new_vectors
                .iter()
                .any(|directory| path.starts_with(directory))
        })
        .count();
    assert_eq!(
        current_count, 17,
        "the separate current Sapling PCZT inventory"
    );
    let payment_vectors = root.join("fixtures/sapling-payments");
    let payment_count = paths
        .iter()
        .filter(|path| path.starts_with(&payment_vectors))
        .count();
    assert_eq!(
        payment_count, 4,
        "the separate Sapling payment PCZT inventory"
    );
    assert_eq!(
        paths.len() - current_count - payment_count,
        797,
        "the pre-upgrade pinned PCZT inventory"
    );
    for path in paths {
        let bytes = fs::read(&path).unwrap();
        let parsed = Pczt::parse(&bytes)
            .unwrap_or_else(|_| panic!("pinned public PCZT no longer parses: {}", path.display()));
        assert_eq!(parsed.serialize().unwrap(), bytes, "{}", path.display());
    }
}

#[test]
fn frozen_account_and_round_envelopes_keep_exact_bytes() {
    let root = workspace().join("crates/vault-core/tests/fixtures/signing-round-v1");
    let mut paths = Vec::new();
    collect(&root, "cbor", &mut paths);
    paths.sort();
    assert_eq!(
        paths.len(),
        44,
        "eight accounts/manifests and fourteen request/response pairs"
    );
    for path in paths {
        let bytes = fs::read(&path).unwrap();
        if path.file_name().unwrap() == "manifest.cbor" {
            let manifest = LogicalSigningManifest::decode(&bytes).unwrap();
            assert_eq!(manifest.encode().unwrap(), bytes, "{}", path.display());
            continue;
        }
        let kind = if path.file_name().unwrap() == "account-export.cbor" {
            UrMessageType::Account
        } else if path
            .file_name()
            .unwrap()
            .to_str()
            .unwrap()
            .ends_with("-request.cbor")
        {
            UrMessageType::RoundRequest
        } else {
            assert!(
                path.file_name()
                    .unwrap()
                    .to_str()
                    .unwrap()
                    .ends_with("-response.cbor")
            );
            UrMessageType::RoundResponse
        };
        let decoded = Message::decode_for_ur_type(kind.as_str(), &bytes).unwrap();
        assert_eq!(decoded.encode().unwrap(), bytes, "{}", path.display());
    }
}
