use super::*;

#[test]
fn all_current_native_corpus_cases_bind_pairing_review_response_and_signed_pczt() {
    for case in NativeCorpusCase::ALL {
        validate_case(case).unwrap_or_else(|error| panic!("{}: {error:#}", case.label()));
    }
}

#[test]
fn corpus_pairing_rejects_substituted_identity() {
    let case = NativeCorpusCase::MainnetOrdinary;
    let material = public_vault_material(case.network()).unwrap();
    let authenticated = material.account_export().unwrap();
    let Message::AccountExport(captured) = Message::decode_for_kind(
        vizor_vault_protocol::MessageKind::Account,
        case.account_export_bytes(),
    )
    .unwrap() else {
        panic!("account export")
    };

    validate_captured_account_identity(case.label(), &captured, &authenticated).unwrap();
    let mut substituted = captured.clone();
    substituted.seed_fingerprint = vizor_vault_protocol::SeedFingerprint::new([0; 32]);
    assert!(
        validate_captured_account_identity(case.label(), &substituted, &authenticated,).is_err()
    );
}

#[test]
fn every_case_rejects_the_opposite_network_policy() {
    for case in NativeCorpusCase::ALL {
        let other = match case.network() {
            NetworkId::Mainnet => NetworkId::Testnet,
            NetworkId::Testnet => NetworkId::Mainnet,
        };
        assert!(
            validate_case_with_policy(case, other).is_err(),
            "{} accepted opposite network",
            case.label()
        );
    }
}

#[test]
fn responses_cannot_be_substituted_between_cases() {
    assert!(
        verify_case_response(
            NativeCorpusCase::MainnetOrdinary,
            NativeCorpusCase::MainnetSelfPayment.response_bytes()
        )
        .is_err()
    );
}

#[test]
fn mobile_response_verifier_rejects_invalid_spend_authorization() {
    let case = NativeCorpusCase::MainnetOrdinary;
    assert_eq!(
        verify_case_response(case, case.response_bytes()).unwrap(),
        2
    );
    use vizor_vault_protocol::signing_round::{SigningRoundResponse, SigningRoundResponseItem};
    let fixture = validate_case(case).unwrap();
    let response = SigningRoundResponse::decode(case.response_bytes()).unwrap();
    let mut signatures = response.children()[0].signatures().to_vec();
    signatures[0].signature[0] ^= 1;
    let changed = SigningRoundResponse::new(
        &fixture.round,
        response.aggregate_review_hash(),
        vec![SigningRoundResponseItem::new(signatures)],
    )
    .unwrap()
    .encode()
    .unwrap();
    assert!(verify_case_response(case, &changed).is_err());
}

#[test]
fn captured_response_verifier_accepts_each_exact_case_and_rejects_malformed_bytes() {
    for case in NativeCorpusCase::ALL {
        let expected = validate_case(case).unwrap().signatures.len();
        assert_eq!(
            verify_case_response(case, case.response_bytes()).unwrap(),
            expected,
            "{}",
            case.label()
        );
    }
    assert!(verify_case_response(NativeCorpusCase::MainnetOrdinary, &[0xa1, 0x01]).is_err());
}

#[test]
fn proven_originals_cannot_be_substituted_between_cases() {
    let left = validate_case(NativeCorpusCase::MainnetOrdinary).unwrap();
    let error = verify_and_finalize_bound_proven_original(
        NativeCorpusCase::MainnetOrdinary.original_pczt(),
        NativeCorpusCase::MainnetSelfPayment.proven_original_pczt(),
        &left.signatures,
        *left.validated.effect_hash(),
    )
    .unwrap_err();
    assert!(error.to_string().contains("outside proofs") || error.to_string().contains("effects"));
}

#[test]
fn signed_proven_rejects_nonproof_and_invalid_proof_mutations() {
    let case = NativeCorpusCase::TestnetMaximumNoChange;
    let fixture = validate_case(case).unwrap();

    let captured = Pczt::parse(case.signed_proven_pczt()).unwrap();
    let changed_metadata = pczt::roles::updater::Updater::new(captured.clone())
        .update_global_with(|mut global| {
            global.set_proprietary("vizor:foreign".to_owned(), vec![1]);
        })
        .finish()
        .serialize()
        .unwrap();
    let error = verify_bound_signed_proven(
        case.signed_pczt(),
        &changed_metadata,
        *fixture.validated.effect_hash(),
    )
    .unwrap_err();
    assert!(error.to_string().contains("outside proofs"));

    let proof = captured.ironwood().zkproof().as_ref().unwrap();
    let locations = case
        .signed_proven_pczt()
        .windows(proof.len())
        .enumerate()
        .filter_map(|(index, window)| (window == proof.as_slice()).then_some(index))
        .collect::<Vec<_>>();
    assert_eq!(locations.len(), 1, "proof must have one wire location");
    let mut changed_proof = case.signed_proven_pczt().to_vec();
    changed_proof[locations[0] + proof.len() / 2] ^= 1;
    let error = verify_bound_signed_proven(
        case.signed_pczt(),
        &changed_proof,
        *fixture.validated.effect_hash(),
    )
    .unwrap_err();
    assert!(
        error
            .to_string()
            .contains("proof or transaction verification failed")
    );
}

#[test]
fn finalizes_all_current_cases_without_sapling_parameters() {
    for case in NativeCorpusCase::ALL {
        verify_and_finalize_case(case)
            .unwrap_or_else(|error| panic!("{}: {error:#}", case.label()));
    }
}

#[test]
fn finalizes_each_current_response_against_the_immutable_case() {
    for case in NativeCorpusCase::ALL {
        verify_and_finalize_case_response(case, case.response_bytes())
            .unwrap_or_else(|error| panic!("{}: {error:#}", case.label()));
    }
    assert!(
        verify_and_finalize_case_response(
            NativeCorpusCase::MainnetOrdinary,
            NativeCorpusCase::MainnetSelfPayment.response_bytes(),
        )
        .is_err()
    );
}
