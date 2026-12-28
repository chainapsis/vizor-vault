use super::*;

#[test]
fn rejects_descriptor_tampering_and_existing_output() {
    let temp = tempfile::tempdir().unwrap();
    let input = temp.path().join("input");
    fs::write(&input, b"retained bytes").unwrap();
    let descriptor = FileDescriptor {
        path: "input".to_owned(),
        bytes: 14,
        sha256: sha256_hex(b"retained bytes"),
    };
    verify_descriptor(&input, &descriptor, 32, "test input").unwrap();
    fs::write(&input, b"changed bytes!").unwrap();
    assert!(
        verify_descriptor(&input, &descriptor, 32, "test input")
            .unwrap_err()
            .to_string()
            .contains("SHA-256 mismatch")
    );

    let output = temp.path().join("report.json");
    fs::write(&output, b"keep").unwrap();
    assert!(
        OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&output)
            .is_err()
    );
    assert_eq!(fs::read(&output).unwrap(), b"keep");
}

#[test]
fn retained_direct_fixture_preserves_counts_and_signature_comparison() {
    let root =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/approved-schedule-producer");
    let report = inspect_root(&root).unwrap();
    let fixtures = report["fixtures"].as_array().unwrap();
    assert_eq!(fixtures.len(), 4);
    let direct = fixtures
        .iter()
        .find(|fixture| fixture["fixture"] == "direct-canonical")
        .unwrap();
    assert_eq!(direct["nodeCount"], 1);
    assert_eq!(direct["nodes"][0]["actions"]["saplingSpends"], 0);
    assert_eq!(direct["nodes"][0]["actions"]["saplingOutputs"], 0);
    assert_eq!(
        direct["nodes"][0]["signatureCoordinates"]["rawOriginalEqualsNativeRequired"],
        true
    );
    assert_eq!(
        report["futureD10"]["aggregateEnvelopeBytes"],
        "not_implemented"
    );
}

#[test]
fn request_mode_measures_a_retained_current_request() {
    let request = Path::new(env!("CARGO_MANIFEST_DIR")).join(
        "../../fixtures/approved-schedule-producer/direct-canonical/nodes/000/single-request.pb",
    );
    let bytes = fs::read(request).unwrap();
    let independent = vizor_vault_test_host::round_fixture::retained_public_request(&bytes);
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("request.pb");
    fs::write(&path, independent.encode().unwrap()).unwrap();
    let report =
        inspect_request_file(&path, vizor_vault_protocol::MessageKind::RoundRequest).unwrap();
    assert_eq!(
        report["schema"],
        "vault.existing-request-resource-measurement.v1"
    );
    assert_eq!(
        report["input"]["kind"],
        vizor_vault_protocol::MessageKind::RoundRequest as u8
    );
    assert_eq!(
        report["transport"]["companion200BytePrimaryCycle"]["status"],
        "measured"
    );
    assert_eq!(report["futureD10"], "not_supported");
}

#[test]
fn duplicate_native_signature_coordinates_are_rejected() {
    let values = [
        SignatureLocation {
            pool: "Orchard".to_owned(),
            action_index: 3,
        },
        SignatureLocation {
            pool: "Orchard".to_owned(),
            action_index: 3,
        },
    ];
    assert!(
        unique_signature_locations(&values)
            .unwrap_err()
            .to_string()
            .contains("duplicates")
    );
}

#[test]
fn unified_rounds_flag_is_explicit_and_exclusive() {
    let (mode, output) = parse_args_from(["--unified-rounds".to_owned()]).unwrap();
    assert!(matches!(mode, InputMode::UnifiedRounds(_)));
    assert!(output.is_none());

    let error = parse_args_from([
        "--unified-rounds".to_owned(),
        "--request".to_owned(),
        "request.pb".to_owned(),
    ])
    .unwrap_err();
    assert!(
        error
            .to_string()
            .contains("--unified-rounds and --request are mutually exclusive")
    );

    let (mode, _) = parse_args_from(Vec::<String>::new()).unwrap();
    assert!(matches!(mode, InputMode::FixtureRoot(_)));
}

#[test]
fn retained_schedule_account_rejects_changed_source_bytes() {
    let mut source = *include_bytes!(
        "../../../../../fixtures/approved-schedule-producer/direct-canonical/account-export.pb"
    );
    let current = vizor_vault_test_host::round_fixture::approved_schedule_account(&source).unwrap();
    assert!(Message::decode_for_kind(vizor_vault_protocol::MessageKind::Account, &current).is_ok());
    source[0] ^= 1;
    assert!(vizor_vault_test_host::round_fixture::approved_schedule_account(&source).is_err());
}

#[test]
fn actual_producer_graphs_bind_round_codecs_and_placeholder_geometry() {
    let root =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/approved-schedule-producer");
    let report = inspect_unified_rounds(&root).unwrap();
    assert_eq!(
        report["schema"],
        "vault.d10-unified-round-geometry-measurement.v1"
    );
    assert_eq!(report["responseEvidence"]["cryptographicallyValid"], false);
    assert_eq!(
        report["responseEvidence"]["mobileRenderAcceptance"],
        "not_implemented"
    );
    let fixtures = report["fixtures"].as_array().unwrap();
    assert_eq!(fixtures.len(), 4);
    for fixture in fixtures {
        let nodes = fixture["nodeCount"].as_u64().unwrap();
        assert_eq!(
            fixture["verifiedForwardEdgeCount"].as_u64().unwrap(),
            nodes - 1
        );
        assert_eq!(fixture["cryptographicResponseValidity"], false);
        for round in fixture["rounds"].as_array().unwrap() {
            assert_eq!(round["fit"], true);
            assert_eq!(
                round["placeholderResponse"]["cryptographicallyValid"],
                false
            );
            assert!(
                round["request"]["primaryFrames200Bytes"].as_u64().unwrap()
                    <= MAX_COMPANION_REQUEST_FRAMES as u64
            );
            assert!(
                round["placeholderResponse"]["primaryFrames882Bytes"]
                    .as_u64()
                    .unwrap()
                    <= MAX_VAULT_RESPONSE_FRAMES as u64
            );
            assert!(
                round["placeholderResponse"]["maximumQrModules"]
                    .as_u64()
                    .unwrap()
                    <= MAX_VAULT_QR_MODULES as u64
            );
        }
    }
    let multi_stage = fixtures
        .iter()
        .find(|fixture| fixture["fixture"] == "multi-stage")
        .unwrap();
    assert!(
        multi_stage["independentRequests"]["requestCount"]
            .as_u64()
            .unwrap()
            > 1
    );
    assert!(multi_stage["rejectedAdjacentMergeCount"].as_u64().unwrap() > 0);
}
