#[path = "../../test-support/current_account.rs"]
mod current_account;
#[path = "../../test-support/domain_capture.rs"]
mod domain_capture;
use std::{
    fs,
    path::{Path, PathBuf},
};

use pczt::Pczt;
use vault_protocol::{Message, UrMessageType};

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
    collect(&root.join("fixtures"), "pczt", &mut paths);
    paths.sort();
    assert!(!paths.is_empty(), "no public PCZT fixtures found");
    for path in paths {
        let bytes = fs::read(&path).unwrap();
        let parsed = Pczt::parse(&bytes)
            .unwrap_or_else(|_| panic!("pinned public PCZT no longer parses: {}", path.display()));
        assert_eq!(parsed.serialize().unwrap(), bytes, "{}", path.display());
    }
}

#[test]
fn frozen_accounts_keep_bytes_and_former_chained_envelopes_are_rejected() {
    let root = workspace().join("fixtures/signing-round-v1");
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
        if kind != UrMessageType::Account {
            assert!(
                Message::decode_for_ur_type(kind.as_str(), &bytes).is_err(),
                "old chain authority must reject: {}",
                path.display()
            );
            continue;
        }
        assert_eq!(
            Message::decode_for_ur_type(kind.as_str(), &bytes),
            Err(vault_protocol::Error::CborShape)
        );
        let bytes = current_account::encoded(&bytes);
        let mut invalid = bytes.clone();
        *invalid.last_mut().unwrap() ^= 1;
        assert_eq!(
            Message::decode_for_ur_type(kind.as_str(), &invalid),
            Err(vault_protocol::Error::AccountCommitmentMismatch)
        );
        let decoded = Message::decode_for_ur_type(kind.as_str(), &bytes).unwrap();
        assert_eq!(decoded.encode().unwrap(), bytes, "{}", path.display());
    }
}
