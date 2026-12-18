use super::*;

fn workspace_root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../..")
}

#[test]
fn comparison_contract_is_static_and_complete() {
    assert_eq!(COMPARISON_RULES.len(), 10);
    assert!(
        COMPARISON_RULES
            .iter()
            .any(|r| r.class == ComparisonClass::ExactBytes)
    );
    assert!(
        COMPARISON_RULES
            .iter()
            .any(|r| r.class == ComparisonClass::RandomizedBoundAndVerified)
    );
    let paths = expected_relative_paths();
    assert_eq!(paths.len(), TOTAL_FILE_COUNT);
    assert_eq!(
        paths.iter().collect::<BTreeSet<_>>().len(),
        TOTAL_FILE_COUNT
    );
    for path in paths {
        comparison_class_for_path(&path).unwrap();
    }
}

#[test]
fn captured_response_fixture_authority_is_explicit_and_strict() {
    let staged = tempfile::tempdir().unwrap();
    assert!(pinned_app_capture(staged.path(), false).is_err());
    assert_eq!(fs::read_dir(staged.path()).unwrap().count(), 0);
    assert!(staged_app_capture("".into()).is_err());
    let selected = staged_app_capture(staged.path().as_os_str().into()).unwrap();
    assert_eq!(selected, staged.path().join(FIXTURE_RELATIVE_DESTINATION));

    let ordinary = fs::read(
        workspace_root()
            .join(FIXTURE_RELATIVE_DESTINATION)
            .join("testnet/base-ordinary-ironwood/rounds/000-response.cbor"),
    )
    .unwrap();
    assert!(
        verify_captured_signing_round_response_at(
            &selected,
            "base-ordinary-ironwood",
            0,
            &ordinary,
        )
        .is_err()
    );
}

#[test]
fn captured_app_response_uses_original_bound_crypto_verification() {
    let capture = tempfile::tempdir().unwrap();
    let root = capture.path().join("independent-capture");
    generate_to_absent_destination(&root, InjectedFailure::None).unwrap();
    let ordinary =
        fs::read(root.join("testnet/base-ordinary-ironwood/rounds/000-response.cbor")).unwrap();
    let receipt =
        verify_captured_signing_round_response_at(&root, "base-ordinary-ironwood", 0, &ordinary)
            .unwrap();
    assert_eq!(receipt.child_count, 1);
    assert_eq!(receipt.signature_count, 1);

    fn signature_start(bytes: &[u8]) -> usize {
        let response = SigningRoundResponse::decode(bytes).unwrap();
        let signature = response.children()[0].signatures()[0].signature.as_ref();
        let offsets = bytes
            .windows(signature.len())
            .enumerate()
            .filter_map(|(index, bytes)| (bytes == signature).then_some(index))
            .collect::<Vec<_>>();
        assert_eq!(offsets.len(), 1);
        offsets[0]
    }
    let ordinary_signature_start = signature_start(&ordinary);
    let mut wrong_signature = ordinary.clone();
    wrong_signature[ordinary_signature_start..ordinary_signature_start + 64].fill(0);
    assert!(
        verify_captured_signing_round_response_at(
            &root,
            "base-ordinary-ironwood",
            0,
            &wrong_signature,
        )
        .is_err()
    );

    let mut bit_flipped_signature = ordinary.clone();
    bit_flipped_signature[ordinary_signature_start + 63] ^= 1;
    assert!(
        verify_captured_signing_round_response_at(
            &root,
            "base-ordinary-ironwood",
            0,
            &bit_flipped_signature,
        )
        .is_err()
    );

    let linked_round_zero =
        fs::read(root.join("testnet/base-owned-transparent-two-round/rounds/000-response.cbor"))
            .unwrap();
    assert!(
        verify_captured_signing_round_response_at(
            &root,
            "base-ordinary-ironwood",
            0,
            &linked_round_zero,
        )
        .is_err()
    );
    assert!(
        verify_captured_signing_round_response_at(
            &root,
            "base-owned-transparent-two-round",
            1,
            &linked_round_zero,
        )
        .is_err()
    );
    let request =
        fs::read(root.join("testnet/base-ordinary-ironwood/rounds/000-request.cbor")).unwrap();
    assert!(
        verify_captured_signing_round_response_at(&root, "base-ordinary-ironwood", 0, &request,)
            .is_err()
    );
    assert!(verify_captured_signing_round_response_at(&root, "unknown", 0, &ordinary).is_err());

    for round_index in 0..2 {
        let hidden = fs::read(root.join(format!(
            "testnet/nfkd-hidden-owned-transparent-two-round/rounds/{round_index:03}-response.cbor"
        )))
        .unwrap();
        let receipt = verify_captured_signing_round_response_at(
            &root,
            "nfkd-hidden-owned-transparent-two-round",
            round_index,
            &hidden,
        )
        .unwrap();
        assert_eq!(receipt.round_index, round_index);
        assert_eq!(receipt.child_count, 1);
        assert_eq!(receipt.signature_count, 1);

        let hidden_signature_start = signature_start(&hidden);
        let mut corrupt = hidden.clone();
        corrupt[hidden_signature_start + 63] ^= 1;
        assert!(
            verify_captured_signing_round_response_at(
                &root,
                "nfkd-hidden-owned-transparent-two-round",
                round_index,
                &corrupt,
            )
            .is_err()
        );
        assert!(
            verify_captured_signing_round_response_at(
                &root,
                "base-owned-transparent-two-round",
                round_index,
                &hidden,
            )
            .is_err()
        );
        let base_response = fs::read(root.join(format!(
            "testnet/base-owned-transparent-two-round/rounds/{round_index:03}-response.cbor"
        )))
        .unwrap();
        assert!(
            verify_captured_signing_round_response_at(
                &root,
                "nfkd-hidden-owned-transparent-two-round",
                round_index,
                &base_response,
            )
            .is_err()
        );
    }
}

#[test]
fn projected_app_cases_use_current_account_and_preserve_signatures() {
    let capture = tempfile::tempdir().unwrap();
    let root = capture.path().join("independent-capture");
    generate_to_absent_destination(&root, InjectedFailure::None).unwrap();
    for (case, rounds) in [
        ("base-ordinary-ironwood", 1),
        ("base-owned-transparent-two-round", 2),
        ("nfkd-hidden-owned-transparent-two-round", 2),
    ] {
        let projected = load_captured_case(&root, case).unwrap();
        let Message::AccountExport(account) = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::Account.as_str(),
            &projected.account_export,
        )
        .unwrap() else {
            panic!("projected account kind")
        };
        SigningAccountContext::from_account_export(&account).unwrap();
        assert_eq!(projected.rounds.len(), rounds);
        for (index, round) in projected.rounds.iter().enumerate() {
            verify_captured_signing_round_response_at(&root, case, index as u32, &round.response)
                .unwrap();
            let current = SigningRoundResponse::decode(&round.response).unwrap();
            let historical = SigningRoundResponse::decode(
                &fs::read(
                    root.join("testnet")
                        .join(case)
                        .join(format!("rounds/{index:03}-response.cbor")),
                )
                .unwrap(),
            )
            .unwrap();
            assert_eq!(current.children(), historical.children());

            let signature = current.children()[0].signatures()[0].signature.as_ref();
            let signature_offsets = round
                .response
                .windows(signature.len())
                .enumerate()
                .filter_map(|(offset, bytes)| (bytes == signature).then_some(offset))
                .collect::<Vec<_>>();
            assert_eq!(signature_offsets.len(), 1);
            let mut wrong_signature = round.response.clone();
            wrong_signature[signature_offsets[0] + signature.len() - 1] ^= 1;
            assert!(
                verify_captured_signing_round_response_at(
                    &root,
                    case,
                    index as u32,
                    &wrong_signature,
                )
                .is_err()
            );

            let request = SigningRoundRequest::decode(&round.request).unwrap();
            let mut wrong_binding = *current.aggregate_review_hash().as_bytes();
            wrong_binding[0] ^= 1;
            let wrong_binding = SigningRoundResponse::new(
                &request,
                ReviewHash::new(wrong_binding),
                current.children().to_vec(),
            )
            .unwrap()
            .encode()
            .unwrap();
            assert!(
                verify_captured_signing_round_response_at(
                    &root,
                    case,
                    index as u32,
                    &wrong_binding,
                )
                .is_err()
            );
        }
    }
}
