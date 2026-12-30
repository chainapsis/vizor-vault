use super::*;
use vizor_vault_test_host::signing_round_verification_fixture::{
    InjectedFailure, generate_to_absent_destination,
};

#[test]
fn packaged_native_accounts_preserve_canonical_bytes() {
    let canonical = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/signing-round-v1");
    assert!(checksum_inventory(&canonical).is_ok());
    let source = tempfile::tempdir().unwrap();
    let root = source.path().join("capture");
    generate_to_absent_destination(&root, InjectedFailure::None).unwrap();
    let output = tempfile::tempdir().unwrap();
    package(&root, output.path(), &checksum_inventory(&root).unwrap()).unwrap();

    let controls = source.path().join("controls");
    signer_faults(&root, &controls).unwrap();
    let manifest: serde_json::Value =
        serde_json::from_slice(&fs::read(controls.join("manifest.json")).unwrap()).unwrap();
    assert_eq!(manifest["cases"].as_array().unwrap().len(), 4);
    assert_eq!(
        fs::read(controls.join("signer/valid-current-request/payload.pb")).unwrap(),
        fs::read(
            output
                .path()
                .join("base-ordinary-ironwood/rounds/000-request.pb")
        )
        .unwrap()
    );
    let index: serde_json::Value =
        serde_json::from_slice(&fs::read(output.path().join("index.json")).unwrap()).unwrap();
    let account_paths = index["files"]
        .as_array()
        .unwrap()
        .iter()
        .filter_map(|entry| entry["path"].as_str())
        .filter(|path| path.ends_with("/account-export.pb"))
        .collect::<Vec<_>>();
    assert_eq!(
        account_paths.len(),
        CASES.len() + vizor_vault_test_host::governance_app_fixture::CASES.len() + 3
    );
    let ordinary_account = fs::read(
        output
            .path()
            .join("base-ordinary-ironwood/account-export.pb"),
    )
    .unwrap();
    for relative in [
        "pq16/account-export.pb",
        "base-owned-sapling-ironwood/account-export.pb",
        "base-external-sapling-ironwood/account-export.pb",
    ] {
        assert!(account_paths.contains(&relative));
        assert_eq!(
            fs::read(output.path().join(relative)).unwrap(),
            ordinary_account
        );
    }
    for relative in account_paths {
        let bytes = fs::read(output.path().join(relative)).unwrap();
        let Message::AccountExport(account) =
            Message::decode_for_kind(MessageKind::Account, &bytes).unwrap()
        else {
            panic!("account fixture decoded as another message type")
        };
        vizor_vault_core::signing_account::SigningAccountContext::from_account_export(&account)
            .unwrap();
        assert_eq!(
            Message::AccountExport(account)
                .encode_zeroizing()
                .unwrap()
                .as_slice(),
            bytes
        );
    }
}
