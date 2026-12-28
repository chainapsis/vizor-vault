use super::*;

#[test]
fn derived_publication_does_not_require_a_retired_native_dto_exporter() {
    let stage = tempfile::tempdir().unwrap();
    let workspace = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    for name in [
        "at-source-limit/frames.json",
        "expected-review-oracle.json",
        "manifest.json",
        "over-source-limit/frames.json",
        "recovery-request/frames.json",
        "request.pb",
    ] {
        let destination = stage
            .path()
            .join("runtime-inputs/source-part-boundary")
            .join(name);
        fs::create_dir_all(destination.parent().unwrap()).unwrap();
        fs::copy(
            workspace.join("fixtures/source-part-boundary").join(name),
            destination,
        )
        .unwrap();
    }
    let native = stage.path().join(NATIVE_VAULT);
    fs::create_dir_all(&native).unwrap();
    for name in ["account-export.pb", "review.json"] {
        fs::copy(
            workspace
                .join("fixtures/hash-domains-v1/native-vault")
                .join(name),
            native.join(name),
        )
        .unwrap();
    }
    fs::create_dir_all(stage.path().join("runtime-inputs/request-qr")).unwrap();
    vizor_vault_test_host::qr_fixture::write_vault_request_fixture(
        &stage.path().join("runtime-inputs/request-qr"),
    )
    .unwrap();
    fs::write(
        native.join("receive-addresses.json"),
        vizor_vault_test_host::receive_fixture::fixture_for_network(
            vizor_vault_protocol::NetworkId::Testnet,
            &fs::read(native.join("account-export.pb")).unwrap(),
            &fs::read(native.join("review.json")).unwrap(),
        )
        .unwrap(),
    )
    .unwrap();
    stage_derived_wire_fixtures(stage.path()).unwrap();
    let extension: serde_json::Value = serde_json::from_slice(
        &fs::read(stage.path().join("derived-wire-fixture-extension.json")).unwrap(),
    )
    .unwrap();
    assert!(extension.get("nativeDtoProducer").is_none());
    assert_eq!(
        extension["retiredNativeDtoFiles"],
        json!([
            "native-review.json",
            "response-display.pb",
            "response-display.json",
        ])
    );
    let files = extension["files"].as_array().unwrap();
    assert_eq!(files.len(), 8);
    for entry in files {
        let path = entry["path"].as_str().unwrap();
        let bytes = fs::read(stage.path().join(path)).unwrap();
        assert_eq!(entry["bytes"], bytes.len());
        assert_eq!(entry["sha256"], hex::encode(Sha256::digest(bytes)));
    }
    for name in [
        "native-review.json",
        "response-display.pb",
        "response-display.json",
    ] {
        assert!(!native.join(name).exists());
    }
}
