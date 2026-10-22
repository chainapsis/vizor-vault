use std::{fs, path::Path};

use serde_json::Value;
use sha2::{Digest, Sha256};
use vault_protocol::logical_manifest::{LogicalOperationId, LogicalSigningManifest};

use vault_test_host::signing_round_verification_fixture::{
    InjectedFailure, TOTAL_FILE_COUNT, compare_trees_by_static_contract, expected_relative_paths,
    generate_to_absent_destination, verify_generated_tree_integrity, verify_tree,
};

#[test]
fn temporary_capture_has_exact_inventory_and_verifies() {
    let temp = tempfile::tempdir().unwrap();
    let destination = temp.path().join("capture");
    generate_to_absent_destination(&destination, InjectedFailure::None).unwrap();
    verify_generated_tree_integrity(&destination).unwrap();
    assert_eq!(expected_relative_paths().len(), TOTAL_FILE_COUNT);

    let malformed = temp.path().join("malformed-response");
    copy_tree(&destination, &malformed);
    let response_path = malformed.join("testnet/base-ordinary-ironwood/rounds/000-response.cbor");
    let mut response = fs::read(&response_path).unwrap();
    response[0] ^= 0x20;
    fs::write(&response_path, response).unwrap();
    refresh_integrity(&malformed);
    verify_generated_tree_integrity(&malformed).unwrap();
    let malformed_error = verify_tree(&malformed).unwrap_err().to_string();
    assert!(
        malformed_error.contains("Cbor")
            || malformed_error.contains("CBOR")
            || malformed_error.contains("canonical")
            || malformed_error.contains("message kind")
    );

    let signature = temp.path().join("signature-corruption");
    copy_tree(&destination, &signature);
    corrupt_first_signature(&signature);
    refresh_integrity(&signature);
    verify_generated_tree_integrity(&signature).unwrap();
    let signature_error = verify_tree(&signature).unwrap_err().to_string();
    assert!(
        signature_error.contains("signature")
            || signature_error.contains("cryptographic")
            || signature_error.contains("secp")
    );

    let binding = temp.path().join("review-binding-corruption");
    copy_tree(&destination, &binding);
    let review_path = binding.join("testnet/base-ordinary-ironwood/rounds/000-review.json");
    let mut review: Value = serde_json::from_slice(&fs::read(&review_path).unwrap()).unwrap();
    review["projectedPrefixDigest"] = Value::String("00".repeat(32));
    fs::write(&review_path, serde_json::to_vec_pretty(&review).unwrap()).unwrap();
    refresh_integrity(&binding);
    verify_generated_tree_integrity(&binding).unwrap();
    assert!(
        verify_tree(&binding)
            .unwrap_err()
            .to_string()
            .contains("review facts")
    );

    let descriptor = temp.path().join("descriptor-corruption");
    copy_tree(&destination, &descriptor);
    let provenance_path = descriptor.join("provenance.json");
    let mut provenance: Value =
        serde_json::from_slice(&fs::read(&provenance_path).unwrap()).unwrap();
    provenance["files"][0]["bytes"] = Value::from(0);
    fs::write(
        &provenance_path,
        serde_json::to_vec_pretty(&provenance).unwrap(),
    )
    .unwrap();
    assert!(
        verify_generated_tree_integrity(&descriptor)
            .unwrap_err()
            .to_string()
            .contains("descriptor length")
    );
    assert_descriptor_mutation(&destination, temp.path(), "descriptor-path", |entry| {
        entry["path"] = Value::String("not/a/corpus/path".into());
    });
    assert_descriptor_mutation(&destination, temp.path(), "descriptor-hash", |entry| {
        entry["sha256"] = Value::String("00".repeat(32));
    });
    assert_descriptor_mutation(&destination, temp.path(), "descriptor-class", |entry| {
        entry["comparison"] = Value::String("not_a_comparison_class".into());
    });

    let extra = temp.path().join("extra-artifact");
    copy_tree(&destination, &extra);
    fs::write(extra.join("extra"), b"unexpected").unwrap();
    assert!(verify_generated_tree_integrity(&extra).is_err());

    let missing = temp.path().join("missing-artifact");
    copy_tree(&destination, &missing);
    fs::remove_file(missing.join("testnet/base-ordinary-ironwood/case.json")).unwrap();
    assert!(verify_generated_tree_integrity(&missing).is_err());

    let semantic = temp.path().join("semantic-case-corruption");
    copy_tree(&destination, &semantic);
    let case_path = semantic.join("testnet/base-ordinary-ironwood/case.json");
    let mut case: Value = serde_json::from_slice(&fs::read(&case_path).unwrap()).unwrap();
    case["members"][0]["effectHash"] = Value::String("00".repeat(32));
    fs::write(&case_path, serde_json::to_vec_pretty(&case).unwrap()).unwrap();
    refresh_integrity(&semantic);
    verify_generated_tree_integrity(&semantic).unwrap();
    assert!(
        verify_tree(&semantic)
            .unwrap_err()
            .to_string()
            .contains("case semantic fields")
    );

    let manifest = temp.path().join("semantic-manifest-corruption");
    copy_tree(&destination, &manifest);
    let manifest_path = manifest.join("testnet/base-ordinary-ironwood/manifest.cbor");
    let original = LogicalSigningManifest::decode(&fs::read(&manifest_path).unwrap()).unwrap();
    let altered = LogicalSigningManifest::new(
        LogicalOperationId::new([0x5a; 32]),
        original.network(),
        original.account_commitment(),
        original.children().to_vec(),
        original.rounds().to_vec(),
        original.edges().to_vec(),
    )
    .unwrap();
    fs::write(&manifest_path, altered.encode().unwrap()).unwrap();
    refresh_integrity(&manifest);
    verify_generated_tree_integrity(&manifest).unwrap();
    assert!(verify_tree(&manifest).is_err());

    let provenance = temp.path().join("semantic-provenance-corruption");
    copy_tree(&destination, &provenance);
    let provenance_path = provenance.join("provenance.json");
    let mut value: Value = serde_json::from_slice(&fs::read(&provenance_path).unwrap()).unwrap();
    value["acceptedBase"] = Value::String("00".repeat(20));
    fs::write(&provenance_path, serde_json::to_vec_pretty(&value).unwrap()).unwrap();
    refresh_checksums_only(&provenance);
    assert!(
        verify_generated_tree_integrity(&provenance)
            .unwrap_err()
            .to_string()
            .contains("accepted base")
    );
}

#[test]
fn temporary_captures_obey_the_fixed_comparison_contract() {
    let temp = tempfile::tempdir().unwrap();
    let first = temp.path().join("first");
    let second = temp.path().join("second");
    generate_to_absent_destination(&first, InjectedFailure::None).unwrap();
    generate_to_absent_destination(&second, InjectedFailure::None).unwrap();
    compare_trees_by_static_contract(&first, &second).unwrap();
}

#[test]
fn temporary_capture_refuses_existing_destination_and_cleans_late_failure() {
    let temp = tempfile::tempdir().unwrap();
    let existing = temp.path().join("existing");
    std::fs::create_dir(&existing).unwrap();
    std::fs::write(existing.join("sentinel"), b"keep").unwrap();
    assert!(generate_to_absent_destination(&existing, InjectedFailure::None).is_err());
    assert_eq!(std::fs::read(existing.join("sentinel")).unwrap(), b"keep");
    #[cfg(unix)]
    {
        use std::os::unix::fs::symlink;
        let dangling = temp.path().join("dangling");
        symlink(temp.path().join("absent-target"), &dangling).unwrap();
        assert!(generate_to_absent_destination(&dangling, InjectedFailure::None).is_err());
        assert!(
            fs::symlink_metadata(&dangling)
                .unwrap()
                .file_type()
                .is_symlink()
        );
    }
    let failed = temp.path().join("failed");
    assert!(generate_to_absent_destination(&failed, InjectedFailure::BeforePublication).is_err());
    assert!(!failed.exists());
}

#[test]
fn frozen_capture_replay_requires_the_authorized_consumer_tree() {
    let root =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../vault-core/tests/fixtures/signing-round-v1");
    verify_tree(&root).unwrap();
    let temp = tempfile::tempdir().unwrap();
    let fresh = temp.path().join("fresh");
    generate_to_absent_destination(&fresh, InjectedFailure::None).unwrap();
    compare_trees_by_static_contract(&root, &fresh).unwrap();
}

fn copy_tree(source: &Path, destination: &Path) {
    fs::create_dir(destination).unwrap();
    for entry in fs::read_dir(source).unwrap() {
        let entry = entry.unwrap();
        let target = destination.join(entry.file_name());
        if entry.file_type().unwrap().is_dir() {
            copy_tree(&entry.path(), &target);
        } else {
            fs::copy(entry.path(), target).unwrap();
        }
    }
}

fn digest(bytes: &[u8]) -> String {
    hex::encode(Sha256::digest(bytes))
}

fn refresh_integrity(root: &Path) {
    let provenance_path = root.join("provenance.json");
    let mut provenance: Value =
        serde_json::from_slice(&fs::read(&provenance_path).unwrap()).unwrap();
    for descriptor in provenance["files"].as_array_mut().unwrap() {
        let path = descriptor["path"].as_str().unwrap();
        let bytes = fs::read(root.join(path)).unwrap();
        descriptor["bytes"] = Value::from(bytes.len());
        descriptor["sha256"] = Value::String(digest(&bytes));
    }
    fs::write(
        &provenance_path,
        serde_json::to_vec_pretty(&provenance).unwrap(),
    )
    .unwrap();
    refresh_checksums_only(root);
}

fn refresh_checksums_only(root: &Path) {
    let paths = expected_relative_paths();
    let mut sums = String::new();
    for path in paths.into_iter().filter(|path| path != "SHA256SUMS") {
        sums.push_str(&format!(
            "{}  {}\n",
            digest(&fs::read(root.join(&path)).unwrap()),
            path
        ));
    }
    fs::write(root.join("SHA256SUMS"), sums).unwrap();
}

fn corrupt_first_signature(root: &Path) {
    let path = root.join("testnet/base-ordinary-ironwood/rounds/000-response.cbor");
    let mut bytes = fs::read(&path).unwrap();
    let response = vault_protocol::signing_round::SigningRoundResponse::decode(&bytes).unwrap();
    let signature = response.children()[0].response().signatures[0].signature;
    let offset = bytes
        .windows(signature.len())
        .position(|window| window == signature)
        .unwrap();
    bytes[offset] ^= 1;
    fs::write(path, bytes).unwrap();
}

fn assert_descriptor_mutation(
    source: &Path,
    parent: &Path,
    name: &str,
    mutate: impl FnOnce(&mut Value),
) {
    let root = parent.join(name);
    copy_tree(source, &root);
    let path = root.join("provenance.json");
    let mut provenance: Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
    mutate(&mut provenance["files"][0]);
    fs::write(path, serde_json::to_vec_pretty(&provenance).unwrap()).unwrap();
    assert!(verify_generated_tree_integrity(&root).is_err());
}
