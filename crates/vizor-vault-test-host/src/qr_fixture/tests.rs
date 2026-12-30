use super::*;
use std::time::Duration;
use vizor_vault_protocol::{QrReassembler, ReceiveStatus};

const REVIEW_KEYS: [&str; 28] = [
    "account_commitment",
    "action_counts",
    "change_index_unusual",
    "consensus_branch_id",
    "conventional_fee_zat",
    "effect_hash",
    "expiry_height",
    "external_debit_zat",
    "external_payment_zat",
    "fee_above_standard",
    "fee_overpay_zat",
    "fee_zat",
    "inputs",
    "network",
    "opaque_zero_outputs",
    "outputs",
    "pool_balances",
    "quantum_safe_inputs",
    "request_digest",
    "request_id",
    "required_signatures",
    "resource_usage",
    "review_hash",
    "schema_version",
    "scope",
    "shielded_sighash",
    "transaction_version",
    "transparent_inputs",
];

#[test]
fn signing_round_qr_fixture_preserves_the_frozen_request() {
    let directory = tempfile::tempdir().unwrap();
    write_signing_round_fixture(directory.path()).unwrap();
    let value: serde_json::Value =
        serde_json::from_slice(&fs::read(directory.path().join("frames.json")).unwrap()).unwrap();
    assert_eq!(value["message"], "SigningRoundRequest");
    assert_eq!(value["maxFragmentDataBytes"], 200);
    let mut decoder = QrReassembler::new_for(MessageKind::RoundRequest);
    let mut complete = None;
    for (index, frame) in value["frames"].as_array().unwrap().iter().enumerate() {
        let fragment = &serde_json::from_value::<Vec<u8>>(frame.clone()).unwrap();
        assert!(fragment.starts_with(&[8, 1, 16, 4]));
        if let ReceiveStatus::Complete(message) = decoder
            .receive(fragment, Duration::from_millis(index as u64))
            .unwrap()
        {
            complete = Some(message);
        }
    }
    assert_eq!(
        complete.unwrap().encode().unwrap(),
        include_bytes!(
            "../../../../fixtures/hash-domains-v1/signing-round-v1/testnet/base-ordinary-ironwood/rounds/000-request.pb"
        )
    );
}

#[test]
fn companion_account_vectors_reproduce_both_public_accounts() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("account-vectors.json");
    write_companion_account_vectors(&path).unwrap();
    let actual = fs::read(&path).unwrap();
    assert_eq!(
        actual,
        include_bytes!("../../../../fixtures/hash-domains-v1/companion-account/vectors.json")
    );
    let document: serde_json::Value = serde_json::from_slice(&actual).unwrap();
    assert_eq!(document["synthetic"], true);
    let cases = document["cases"].as_array().unwrap();
    assert_eq!(cases.len(), 2);
    for (case, original) in cases.iter().zip([
        include_bytes!(
            "../../../../fixtures/hash-domains-v1/native-producer-roundtrip/testnet-ordinary/account-export.pb"
        )
        .as_slice(),
        ACCOUNT,
    ]) {
        assert_eq!(
            hex::decode(case["envelope_hex"].as_str().unwrap()).unwrap(),
            original
        );
        assert_eq!(
            case["envelope_sha256"],
            hex::encode(crate::fixture::sha256(original))
        );
        assert_eq!(case["kind"], MessageKind::Account as u32);
        assert!(case.get("fragment_data_bytes").is_none());
        assert!(case.get("primary_frames").is_none());
        let frame:Vec<u8>=serde_json::from_value(case["frame"].clone()).unwrap();
        assert_eq!(vizor_vault_protocol::frame_kind(&frame), MessageKind::Account);
        let mut receiver = QrReassembler::new_for(MessageKind::Account);
        let ReceiveStatus::Complete(message) =
            receiver.receive(&frame, Duration::ZERO).unwrap()
        else {
            panic!("single account QR must complete immediately")
        };
        assert_eq!(message.encode().unwrap(), original);
    }
}

#[test]
fn native_producer_profiles_include_the_review_bound_to_the_exact_request() {
    use crate::native_producer_spend_fixture::{NativeProducerProfile, validate_fixture};

    for profile in NativeProducerProfile::ALL {
        let directory = tempfile::tempdir().unwrap();
        write_native_producer_request_fixture(directory.path(), profile).unwrap();
        let review: serde_json::Value =
            serde_json::from_slice(&fs::read(directory.path().join("review.json")).unwrap())
                .unwrap();
        let fixture = validate_fixture(profile).unwrap();
        assert_eq!(review["schema_version"], 1);
        assert_eq!(
            review["request_digest"],
            hex::encode(fixture.validated.request_digest().as_bytes())
        );
        assert_eq!(
            review["review_hash"],
            hex::encode(fixture.validated.review_hash().as_bytes())
        );
        assert_eq!(
            review["required_signatures"].as_array().unwrap().len(),
            fixture.validated.required_signatures().len()
        );
        verify_frames(
            &directory.path().join("frames.json"),
            profile.request_bytes(),
            128,
            MessageKind::RoundRequest,
        )
        .unwrap();
    }
}

#[test]
fn native_corpus_request_fixtures_cover_all_eight_exact_inputs_and_reviews() {
    use crate::native_producer_corpus::{NativeCorpusCase, validate_case};

    let root = tempfile::tempdir().unwrap();
    for case in NativeCorpusCase::ALL {
        let destination = root.path().join(case.label());
        write_native_corpus_request_fixture(&destination, case)
            .unwrap_or_else(|error| panic!("{}: {error:#}", case.label()));
        assert_eq!(
            fs::read(destination.join("account-export.pb")).unwrap(),
            case.account_export_bytes()
        );
        assert_eq!(
            fs::read(destination.join("request.pb")).unwrap(),
            case.request_bytes()
        );
        assert_eq!(
            fs::read(destination.join("source-manifest.json")).unwrap(),
            case.source_manifest()
        );
        verify_native_corpus_account_frames(&destination.join("account-qr/frames.json"), case)
            .unwrap();
        verify_frames(
            &destination.join("request-qr/frames.json"),
            case.request_bytes(),
            128,
            MessageKind::RoundRequest,
        )
        .unwrap();
        let review_bytes = fs::read(destination.join("expected-review.json")).unwrap();
        assert!(review_bytes.len() <= 128 * 1024);
        let review: serde_json::Value = serde_json::from_slice(&review_bytes).unwrap();
        let keys = review
            .as_object()
            .unwrap()
            .keys()
            .map(String::as_str)
            .collect::<Vec<_>>();
        assert_eq!(keys, REVIEW_KEYS);
        assert_eq!(review["quantum_safe_inputs"], json!([]));
        assert_eq!(review["transparent_inputs"], json!([]));
        let validated = validate_case(case).unwrap();
        assert_eq!(review["schema_version"], 1);
        assert_eq!(review["network"], network(case.network()));
        assert_eq!(
            review["review_hash"],
            hex::encode(validated.validated.review_hash().as_bytes())
        );
        assert_eq!(review["scope"], json!({"kind": "single"}));

        let manifest: serde_json::Value =
            serde_json::from_slice(&fs::read(destination.join("manifest.json")).unwrap()).unwrap();
        assert_eq!(manifest["case"], case.label());
        assert_eq!(manifest["network"], network(case.network()));
        assert!(manifest.get("source").is_none());
        assert_eq!(manifest["proof_or_finalization_verified"], false);
        assert!(write_native_corpus_request_fixture(&destination, case).is_err());
    }
}

#[test]
fn native_corpus_response_fixtures_verify_authorization_and_exact_transport() {
    use crate::native_producer_corpus::NativeCorpusCase;

    let root = tempfile::tempdir().unwrap();
    for case in NativeCorpusCase::ALL {
        let destination = root.path().join(case.label());
        write_native_corpus_response_fixture(&destination, case, case.response_bytes())
            .unwrap_or_else(|error| panic!("{}: {error:#}", case.label()));
        assert_eq!(
            fs::read(destination.join("response.pb")).unwrap(),
            case.response_bytes()
        );
        let frames = destination.join("response-qr/frames.json");
        verify_native_corpus_response_frames(&frames, case, case.response_bytes()).unwrap();
        let matrices: serde_json::Value = serde_json::from_slice(
            &fs::read(destination.join("response-qr/expected-matrices.json")).unwrap(),
        )
        .unwrap();
        let entries = matrices["frames"].as_array().unwrap();
        assert!(!entries.is_empty() && entries.len() <= 12);
        for (index, entry) in entries.iter().enumerate() {
            let size = entry["size"].as_u64().unwrap() as usize;
            assert!(size <= 117);
            assert_eq!(entry["index"], index);
            assert_eq!(entry["count"], entries.len());
            let modules = entry["modules"].as_str().unwrap();
            assert_eq!(modules.len(), size * size);
            assert!(modules.bytes().all(|byte| matches!(byte, b'0' | b'1')));
        }
        assert!(
            write_native_corpus_response_fixture(&destination, case, case.response_bytes())
                .is_err()
        );
    }
}

#[test]
fn native_corpus_response_transport_rejects_case_substitution() {
    use crate::native_producer_corpus::NativeCorpusCase;

    let case = NativeCorpusCase::MainnetOrdinary;
    let directory = tempfile::tempdir().unwrap();
    let destination = directory.path().join("response");
    write_native_corpus_response_fixture(&destination, case, case.response_bytes()).unwrap();
    assert!(
        verify_native_corpus_response_frames(
            &destination.join("response-qr/frames.json"),
            NativeCorpusCase::MainnetSelfPayment,
            case.response_bytes(),
        )
        .is_err()
    );
}

#[test]
fn native_corpus_account_transport_accepts_exact_mainnet_and_testnet_cases() {
    use crate::native_producer_corpus::NativeCorpusCase;

    let root = tempfile::tempdir().unwrap();
    for case in [
        NativeCorpusCase::TestnetMaximumNoChange,
        NativeCorpusCase::MainnetOrdinary,
    ] {
        let destination = root.path().join(case.label());
        write_message(
            &destination,
            case.account_export_bytes(),
            256,
            MessageKind::Account,
            "AccountExport",
        )
        .unwrap();
        verify_native_corpus_account_frames(&destination.join("frames.json"), case)
            .unwrap_or_else(|error| panic!("{}: {error:#}", case.label()));
    }
}

#[test]
fn native_corpus_account_transport_rejects_substitution_and_bad_frames() {
    use crate::native_producer_corpus::NativeCorpusCase;

    let mainnet = NativeCorpusCase::MainnetOrdinary;
    let directory = tempfile::tempdir().unwrap();
    let account = directory.path().join("account");
    write_message(
        &account,
        mainnet.account_export_bytes(),
        256,
        MessageKind::Account,
        "AccountExport",
    )
    .unwrap();
    let frames = account.join("frames.json");
    assert!(
        verify_native_corpus_account_frames(&frames, NativeCorpusCase::TestnetMaximumNoChange,)
            .is_err()
    );

    let wrong_message = directory.path().join("wrong-message");
    write_message(
        &wrong_message,
        mainnet.request_bytes(),
        250,
        MessageKind::RoundRequest,
        "SigningRoundRequest",
    )
    .unwrap();
    assert!(
        verify_native_corpus_account_frames(&wrong_message.join("frames.json"), mainnet).is_err()
    );

    let report: serde_json::Value = serde_json::from_slice(&fs::read(&frames).unwrap()).unwrap();
    let mut incomplete = report.clone();
    incomplete["frames"].as_array_mut().unwrap().pop();
    fs::write(&frames, serde_json::to_vec(&incomplete).unwrap()).unwrap();
    assert!(verify_native_corpus_account_frames(&frames, mainnet).is_err());

    fs::write(&frames, b"{\"frames\":[7]}").unwrap();
    assert!(verify_native_corpus_account_frames(&frames, mainnet).is_err());
}

#[test]
fn native_immediate_request_fixtures_bind_all_four_effects_and_full_reviews() {
    use crate::native_immediate_corpus::{NativeImmediateCase, validate_case};

    let root = tempfile::tempdir().unwrap();
    for case in NativeImmediateCase::ALL {
        let destination = root.path().join(case.label());
        write_native_immediate_request_fixture(&destination, case)
            .unwrap_or_else(|error| panic!("{}: {error:#}", case.label()));
        assert_eq!(
            fs::read(destination.join("request.pb")).unwrap(),
            case.request_bytes()
        );
        assert_eq!(
            fs::read(destination.join("account-export.pb")).unwrap(),
            case.account_export_bytes().unwrap().as_slice()
        );
        verify_native_immediate_account_frames(&destination.join("account-qr/frames.json"), case)
            .unwrap();
        verify_frames(
            &destination.join("request-qr/frames.json"),
            case.request_bytes(),
            128,
            MessageKind::RoundRequest,
        )
        .unwrap();
        let request_frames: serde_json::Value =
            serde_json::from_slice(&fs::read(destination.join("request-qr/frames.json")).unwrap())
                .unwrap();
        let expected_primary_frames = match case.input_count() {
            // The single-child framing grows by two bytes when both length varints widen.
            3 => 22,
            17 => 105,
            count => panic!("unexpected Immediate input count: {count}"),
        };
        let expected_bytes = match case {
            NativeImmediateCase::MainnetThree => 4_341,
            NativeImmediateCase::TestnetThree => 4_340,
            NativeImmediateCase::MainnetSeventeen => 20_821,
            NativeImmediateCase::TestnetSeventeen => 20_820,
        };
        assert_eq!(case.request_bytes().len(), expected_bytes);
        assert_eq!(
            expected_bytes.div_ceil(IMMEDIATE_REQUEST_FRAGMENT_DATA_BYTES),
            expected_primary_frames
        );
        assert_eq!(
            request_frames["maxFragmentDataBytes"],
            IMMEDIATE_REQUEST_FRAGMENT_DATA_BYTES
        );
        assert_eq!(
            request_frames["cadenceMs"],
            IMMEDIATE_REQUEST_PRIMARY_FRAME_INTERVAL_MS
        );
        assert_eq!(
            request_frames["frames"].as_array().unwrap().len(),
            expected_primary_frames
        );

        let review: serde_json::Value =
            serde_json::from_slice(&fs::read(destination.join("expected-review.json")).unwrap())
                .unwrap();
        assert_eq!(
            review
                .as_object()
                .unwrap()
                .keys()
                .map(String::as_str)
                .collect::<Vec<_>>(),
            REVIEW_KEYS
        );
        let validated = validate_case(case).unwrap();
        assert_eq!(review["network"], network(case.network()));
        assert_eq!(review["external_payment_zat"], 0);
        assert_eq!(review["external_debit_zat"], case.fee_zat());
        assert_eq!(review["fee_zat"], case.fee_zat());
        assert_eq!(review["outputs"].as_array().unwrap().len(), 1);
        assert_eq!(review["outputs"][0]["role"], "owned_internal");
        assert_eq!(review["outputs"][0]["amount_zat"], case.migrated_zat());
        assert_eq!(
            review["outputs"][0]["address"],
            validated.review.outputs[0].address
        );
        assert_eq!(
            review["required_signatures"].as_array().unwrap().len(),
            case.input_count()
        );

        let manifest: serde_json::Value =
            serde_json::from_slice(&fs::read(destination.join("manifest.json")).unwrap()).unwrap();
        assert_eq!(manifest["synthetic_only"], true);
        assert!(manifest.get("source").is_none());
        assert_eq!(manifest["target_amount_zat"], case.migrated_zat());
        assert_eq!(manifest["external_payment_zat"], 0);
        assert_eq!(
            manifest["request_transport"]["fragment_data_bytes"],
            IMMEDIATE_REQUEST_FRAGMENT_DATA_BYTES
        );
        assert_eq!(
            manifest["request_transport"]["primary_frame_interval_ms"],
            IMMEDIATE_REQUEST_PRIMARY_FRAME_INTERVAL_MS
        );
        assert_eq!(
            manifest["request_transport"]["primary_frame_count"],
            expected_primary_frames
        );
        assert_eq!(
            manifest["request_transport"]["scope"],
            "companion_primary_cycle_configuration"
        );
        assert_eq!(manifest["request_transport"]["camera_measurement"], false);
        assert_eq!(manifest["all_note_selection_authenticated"], false);
        assert_eq!(manifest["proof_or_finalization_verified"], false);
        assert_eq!(
            manifest["immutable_binding"]["reviewHash"],
            hex::encode(validated.review_hash.as_bytes())
        );
        assert!(write_native_immediate_request_fixture(&destination, case).is_err());
    }
    assert!(
        verify_native_immediate_account_frames(
            &root.path().join("main-immediate-3/account-qr/frames.json"),
            NativeImmediateCase::TestnetThree,
        )
        .is_err()
    );
}

#[test]
fn native_immediate_response_fixtures_bind_case_signatures_and_transport() {
    use crate::native_immediate_corpus::NativeImmediateCase;

    let root = tempfile::tempdir().unwrap();
    for case in NativeImmediateCase::ALL {
        let destination = root.path().join(case.label());
        write_native_immediate_response_fixture(&destination, case, case.response_bytes())
            .unwrap_or_else(|error| panic!("{}: {error:#}", case.label()));
        assert_eq!(
            fs::read(destination.join("response.pb")).unwrap(),
            case.response_bytes()
        );
        verify_native_immediate_response_frames(
            &destination.join("response-qr/frames.json"),
            case,
            case.response_bytes(),
        )
        .unwrap();
        let manifest: serde_json::Value =
            serde_json::from_slice(&fs::read(destination.join("manifest.json")).unwrap()).unwrap();
        assert_eq!(manifest["signature_count"], case.input_count());
        assert_eq!(manifest["proof_or_finalization_verified"], false);
    }

    assert!(
        verify_native_immediate_response_frames(
            &root.path().join("main-immediate-3/response-qr/frames.json"),
            NativeImmediateCase::TestnetThree,
            NativeImmediateCase::MainnetThree.response_bytes(),
        )
        .is_err()
    );
}

#[test]
fn generated_frames_reassemble_exact_frozen_request_and_have_white_quiet_zone() {
    let destination = tempfile::tempdir().unwrap();
    write_fixture(destination.path()).unwrap();
    let manifest: serde_json::Value =
        serde_json::from_slice(&fs::read(destination.path().join("frames.json")).unwrap()).unwrap();
    assert_eq!(manifest["maxFragmentDataBytes"], MAX_FRAGMENT_DATA_BYTES);
    assert_eq!(manifest["cadenceMs"], DEFAULT_FRAME_INTERVAL_MS);
    let frames = manifest["frames"].as_array().unwrap();
    assert!(frames.len() > 1);
    let mut receiver = QrReassembler::new_for(MessageKind::RoundRequest);
    for (index, frame) in frames.iter().enumerate() {
        let frame = &serde_json::from_value::<Vec<u8>>(frame.clone()).unwrap();
        let status = receiver.receive(frame, Duration::ZERO).unwrap();
        if index + 1 == frames.len() {
            let ReceiveStatus::Complete(message) = status else {
                panic!("not complete")
            };
            assert_eq!(message.encode().unwrap(), REQUEST);
        }
        let code = crate::binary_qr::render(frame).unwrap();
        let pgm = fs::read(destination.path().join(format!("frame-{index:03}.pgm"))).unwrap();
        let width = (code.width() + 2 * QUIET) * SCALE;
        let header = format!("P5\n{width} {width}\n255\n");
        assert!(pgm.starts_with(header.as_bytes()));
        let pixels = &pgm[header.len()..];
        assert_eq!(pixels.len(), width * width);
        for y in 0..width {
            for x in 0..width {
                let pixel = pixels[y * width + x];
                assert!(pixel == 0 || pixel == 255);
                if x < QUIET * SCALE
                    || y < QUIET * SCALE
                    || x >= width - QUIET * SCALE
                    || y >= width - QUIET * SCALE
                {
                    assert_eq!(pixel, 255);
                }
            }
        }
    }
}

#[test]
fn account_verifier_requires_exact_original_account_and_complete_bounded_frames() {
    let directory = tempfile::tempdir().unwrap();
    write_account_fixture(directory.path()).unwrap();
    let path = directory.path().join("frames.json");
    let manifest: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
    assert_eq!(
        manifest["maxFragmentDataBytes"],
        ACCOUNT_FRAGMENT_DATA_BYTES
    );
    assert_eq!(manifest["frames"].as_array().unwrap().len(), 1);
    verify_account_frames(&path).unwrap();
    let mut manifest = manifest;
    manifest["frames"].as_array_mut().unwrap().pop();
    fs::write(&path, serde_json::to_vec(&manifest).unwrap()).unwrap();
    assert!(verify_account_frames(&path).is_err());
    write_fixture(directory.path()).unwrap();
    assert!(verify_account_frames(&path).is_err());
    fs::write(&path, vec![0; 96 * 1024 + 1]).unwrap();
    assert!(verify_account_frames(&path).is_err());
}

#[test]
fn vault_request_frames_require_the_original_vault_account_request() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("frames.json");
    write_vault_request_fixture(directory.path()).unwrap();
    verify_vault_request_frames(&path).unwrap();
    assert!(verify_account_frames(&path).is_err());
    let mut manifest: serde_json::Value =
        serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
    manifest["frames"].as_array_mut().unwrap().pop();
    fs::write(&path, serde_json::to_vec(&manifest).unwrap()).unwrap();
    assert!(verify_vault_request_frames(&path).is_err());
    write_fixture(directory.path()).unwrap();
    assert!(verify_vault_request_frames(&path).is_err());
    fs::write(&path, vec![0; 96 * 1024 + 1]).unwrap();
    assert!(verify_vault_request_frames(&path).is_err());
}

#[test]
fn response_frames_require_exact_canonical_complete_response() {
    let original = include_bytes!("../../../../fixtures/hash-domains-v1/native-vault/response.pb");
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("frames.json");
    write_response_fixture(directory.path(), original).unwrap();
    verify_response_frames(&path, original).unwrap();
    assert!(
        verify_response_frames(
            &path,
            include_bytes!(
                "../../../../fixtures/hash-domains-v1/native-producer-roundtrip/testnet-ordinary/response.pb"
            )
        )
        .is_err()
    );
    assert!(verify_response_frames(&path, include_bytes!(
        "../../../../fixtures/hash-domains-v1/signing-round-v1/testnet/base-ordinary-ironwood/rounds/000-response.pb"
    )).is_err());
    assert!(verify_response_frames(&path, ACCOUNT).is_err());
    assert!(write_response_fixture(directory.path(), ACCOUNT).is_err());
    assert!(write_response_fixture(directory.path(), &vec![0; 1537]).is_err());
    let mut report: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
    let extra = report["frames"][0].clone();
    report["frames"].as_array_mut().unwrap().push(extra);
    fs::write(&path, serde_json::to_vec(&report).unwrap()).unwrap();
    assert!(verify_response_frames(&path, original).is_err());
    report["frames"] = json!([]);
    fs::write(&path, serde_json::to_vec(&report).unwrap()).unwrap();
    assert!(verify_response_frames(&path, original).is_err());
    fs::write(&path, vec![0; 96 * 1024 + 1]).unwrap();
    assert!(verify_response_frames(&path, original).is_err());
}

#[test]
fn account_frames_require_exact_context_and_complete_transport() {
    let original = synthetic_vault_account_context().unwrap();
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("frames.json");
    write_message(
        directory.path(),
        &original,
        256,
        MessageKind::Account,
        "AccountExport",
    )
    .unwrap();
    verify_account_export_frames(&path, &original).unwrap();
    assert_eq!(original.as_slice(), SHIELDED_ACCOUNT);
    verify_account_export_frames(&path, SHIELDED_ACCOUNT).unwrap();
    assert!(verify_account_export_frames(&path, CURRENT_ACCOUNT).is_err());
    assert_eq!(CURRENT_ACCOUNT, ACCOUNT);
    assert_eq!(&original[..original.len() - 144], ACCOUNT);
    assert!(
        verify_account_export_frames(&path, &foreign_synthetic_vault_account_context().unwrap())
            .is_err()
    );

    let report: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
    let mut incomplete = report.clone();
    incomplete["frames"].as_array_mut().unwrap().pop();
    fs::write(&path, serde_json::to_vec(&incomplete).unwrap()).unwrap();
    assert!(verify_account_export_frames(&path, &original).is_err());
}

#[test]
fn protected_vault_account_fixture_matches_native_primary_cycle() {
    let directory = tempfile::tempdir().unwrap();
    write_vault_account_context_fixture(directory.path()).unwrap();
    let expected = fs::read(directory.path().join("account-export.pb")).unwrap();
    let path = directory.path().join("frames.json");
    let manifest: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
    let frames = manifest["frames"].as_array().unwrap();
    assert_eq!(
        frames.len(),
        2,
        "native account display starts with two primary frames"
    );
    let message = Message::decode_for_kind(MessageKind::Account, &expected).unwrap();
    let mut native =
        QrFrameEncoder::for_account_multipart(&message, expected.len().div_ceil(2)).unwrap();
    for frame in frames {
        assert!(*frame == json!(native.next_frame().unwrap()));
    }
    verify_vault_account_context_frames(&path, &expected).unwrap();
}

#[test]
fn protected_vault_account_fixture_uses_binary_header() {
    let directory = tempfile::tempdir().unwrap();
    write_vault_account_context_fixture(directory.path()).unwrap();
    let manifest: serde_json::Value =
        serde_json::from_slice(&fs::read(directory.path().join("frames.json")).unwrap()).unwrap();
    for frame in manifest["frames"].as_array().unwrap() {
        let frame = &serde_json::from_value::<Vec<u8>>(frame.clone()).unwrap();
        assert!(
            frame.starts_with(&[8, 1, 16, 1]),
            "native account QR frame header"
        );
    }
}

#[test]
fn protected_vault_account_fixture_rejects_every_other_expected_identity() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("frames.json");
    write_vault_account_context_fixture(directory.path()).unwrap();
    let expected = fs::read(directory.path().join("account-export.pb")).unwrap();
    let manifest: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
    assert_eq!(manifest["maxFragmentDataBytes"], expected.len().div_ceil(2));
    assert_eq!(manifest["frames"].as_array().unwrap().len(), 2);
    assert_eq!(manifest["cadenceMs"], 500);
    verify_vault_account_context_frames(&path, &expected).unwrap();

    assert_eq!(expected.as_slice(), SHIELDED_ACCOUNT);
    verify_vault_account_context_frames(&path, SHIELDED_ACCOUNT).unwrap();
    assert!(verify_vault_account_context_frames(&path, CURRENT_ACCOUNT).is_err());
    assert_eq!(CURRENT_ACCOUNT, ACCOUNT);
    assert_eq!(&expected[..expected.len() - 144], ACCOUNT);
    let Message::AccountExport(expected_account) =
        Message::decode_for_kind(MessageKind::Account, &expected).unwrap()
    else {
        panic!("expected account export fixture")
    };

    let foreign = foreign_synthetic_vault_account_context().unwrap();
    assert_ne!(foreign.as_slice(), expected);
    let Message::AccountExport(foreign_account) =
        Message::decode_for_kind(MessageKind::Account, &foreign).unwrap()
    else {
        panic!("foreign account export fixture")
    };
    vizor_vault_core::AccountContext::from_account_export(&foreign_account).unwrap();
    assert_eq!(foreign_account.network, expected_account.network);
    assert_eq!(
        foreign_account.account_index,
        expected_account.account_index
    );
    assert_ne!(
        foreign_account.seed_fingerprint,
        expected_account.seed_fingerprint
    );
    assert_ne!(
        foreign_account.canonical_ufvk,
        expected_account.canonical_ufvk
    );
    assert_ne!(
        foreign_account.account_commitment,
        expected_account.account_commitment
    );
    assert!(verify_vault_account_context_frames(&path, &foreign).is_err());

    let report: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
    let mut incomplete = report.clone();
    incomplete["frames"].as_array_mut().unwrap().pop();
    fs::write(&path, serde_json::to_vec(&incomplete).unwrap()).unwrap();
    assert!(verify_vault_account_context_frames(&path, &expected).is_err());
    fs::write(&path, vec![0; 96 * 1024 + 1]).unwrap();
    assert!(verify_vault_account_context_frames(&path, &expected).is_err());
}

#[test]
fn account_export_uses_canonical_orchard_sapling_and_transparent_components() {
    let (_, compiled, bytes) = synthetic_vault_compiled_account().unwrap();
    assert_eq!(bytes.as_slice(), SHIELDED_ACCOUNT);
    assert_eq!(CURRENT_ACCOUNT, ACCOUNT);
    assert_eq!(&bytes[..bytes.len() - 144], ACCOUNT);
    assert_eq!(
        bytes,
        Message::AccountExport(compiled.clone())
            .encode_zeroizing()
            .unwrap()
    );
    let Message::AccountExport(pairing) = Message::decode_for_kind(
        MessageKind::Account,
        &synthetic_vault_account_context().unwrap(),
    )
    .unwrap() else {
        panic!("account export context")
    };
    assert_eq!(pairing, compiled);
    vizor_vault_core::AccountContext::from_account_export(&pairing).unwrap();

    let directory = tempfile::tempdir().unwrap();
    write_vault_compiled_account_fixture(directory.path()).unwrap();
    assert_eq!(
        fs::read(directory.path().join("compiled-account-export.pb")).unwrap(),
        Message::AccountExport(compiled)
            .encode_zeroizing()
            .unwrap()
            .as_slice()
    );
}
