use super::*;

#[test]
fn producer_index_binds_every_imported_data_file() {
    let index: ProducerIndex = serde_json::from_slice(INDEX_BYTES).unwrap();
    let mut embedded = vec![("cases.json", CASES_BYTES)];
    for case in NativeImmediateCase::ALL {
        embedded.extend(case.indexed_files());
    }
    embedded.sort_unstable_by_key(|(path, _)| *path);
    let mut indexed = index.files.iter().collect::<Vec<_>>();
    indexed.sort_unstable_by_key(|entry| entry.path.as_str());
    assert_eq!(embedded.len(), 21);
    assert_eq!(indexed.len(), embedded.len());
    for ((path, bytes), entry) in embedded.into_iter().zip(indexed) {
        assert_eq!(entry.path, path);
        assert_eq!(entry.bytes, bytes.len());
        assert_eq!(entry.sha256, hex::encode(Sha256::digest(bytes)));
    }
}

#[test]
fn all_four_immediate_cases_pass_shared_single_admission_and_original_signatures() {
    for case in NativeImmediateCase::ALL {
        let validated =
            validate_case(case).unwrap_or_else(|error| panic!("{}: {error:#}", case.label()));
        assert_eq!(validated.signatures.len(), case.input_count());
    }
}

#[test]
fn immediate_cases_reject_opposite_network_and_substituted_response() {
    for case in NativeImmediateCase::ALL {
        let other = match case.network() {
            NetworkId::Mainnet => NetworkId::Testnet,
            NetworkId::Testnet => NetworkId::Mainnet,
        };
        assert!(validate_case_with_network(case, other).is_err());
    }

    let case = NativeImmediateCase::MainnetThree;
    assert!(
        validate_case_bytes(
            case,
            case.network(),
            case.bytes().original,
            case.bytes().request,
            NativeImmediateCase::TestnetThree.bytes().response
        )
        .is_err()
    );
}

#[test]
fn actual_admission_rejects_request_original_and_signature_mutations() {
    let case = NativeImmediateCase::MainnetThree;
    let bytes = case.bytes();

    use vizor_vault_protocol::signing_round::{
        SigningRoundRequest, SigningRoundResponse, SigningRoundResponseItem,
    };
    let round = SigningRoundRequest::decode(bytes.request).unwrap();
    let request = round.children()[0].request();
    let wrong_network = match case.network() {
        NetworkId::Mainnet => NetworkId::Testnet,
        NetworkId::Testnet => NetworkId::Mainnet,
    };
    let wrong_network_request = crate::round_fixture::single_request(
        SigningRequest::new(
            request.request_id,
            wrong_network,
            request.account_commitment,
            request.pczt().to_vec(),
        )
        .unwrap(),
    )
    .unwrap()
    .encode()
    .unwrap();
    assert!(
        validate_case_bytes(
            case,
            case.network(),
            bytes.original,
            &wrong_network_request,
            bytes.response,
        )
        .is_err()
    );

    let original = Pczt::parse(bytes.original).unwrap();
    let missing_owner = Redactor::new(original)
        .redact_global_with(|mut global| global.redact_proprietary(VIZOR_OWNER_KEY))
        .finish()
        .serialize()
        .unwrap();
    assert!(
        validate_case_bytes(
            case,
            case.network(),
            &missing_owner,
            bytes.request,
            bytes.response,
        )
        .is_err()
    );

    let changed_compact = pczt::roles::updater::Updater::new(Pczt::parse(request.pczt()).unwrap())
        .update_global_with(|mut global| {
            global.set_proprietary("vizor:foreign".to_owned(), vec![1]);
        })
        .finish()
        .serialize()
        .unwrap();
    let changed_compact_request = crate::round_fixture::single_request(
        SigningRequest::new(
            request.request_id,
            request.network,
            request.account_commitment,
            changed_compact,
        )
        .unwrap(),
    )
    .unwrap()
    .encode()
    .unwrap();
    assert!(
        validate_case_bytes(
            case,
            case.network(),
            bytes.original,
            &changed_compact_request,
            bytes.response,
        )
        .is_err()
    );

    for mutation in [
        |signatures: &mut Vec<ActionSignature>| {
            signatures.pop();
        },
        |signatures: &mut Vec<ActionSignature>| {
            signatures.last_mut().unwrap().action_index = 99;
        },
    ] {
        let response = SigningRoundResponse::decode(bytes.response).unwrap();
        let mut signatures = response.children()[0].signatures().to_vec();
        mutation(&mut signatures);
        let mutated = SigningRoundResponse::new(
            &round,
            response.aggregate_review_hash(),
            vec![SigningRoundResponseItem::new(signatures)],
        )
        .unwrap()
        .encode()
        .unwrap();
        assert!(
            validate_case_bytes(
                case,
                case.network(),
                bytes.original,
                bytes.request,
                &mutated,
            )
            .is_err()
        );
    }

    let duplicate = SigningRoundResponse::decode(bytes.response).unwrap();
    let mut signatures = duplicate.children()[0].signatures().to_vec();
    signatures.push(signatures[0].clone());
    assert!(
        SigningRoundResponse::new(
            &round,
            duplicate.aggregate_review_hash(),
            vec![SigningRoundResponseItem::new(signatures)]
        )
        .is_err(),
        "duplicate signature location must be rejected before admission"
    );
}

#[test]
fn diagnostic_review_mutation_does_not_change_production_admission() {
    let case = NativeImmediateCase::MainnetThree;
    let bytes = case.bytes();
    let admitted = validate_case_bytes(
        case,
        case.network(),
        bytes.original,
        bytes.request,
        bytes.response,
    )
    .unwrap();

    let mut review: serde_json::Value = serde_json::from_slice(bytes.review).unwrap();
    review["fee_zat"] = serde_json::json!(1);
    assert!(
        ensure_immediate_shape(
            case,
            &admitted.review,
            &serde_json::to_vec(&review).unwrap(),
        )
        .is_err()
    );
}

#[test]
#[ignore = "builds real post-NU6.3 Orchard proofs"]
fn all_four_immediate_cases_reprove_and_extract() {
    for case in NativeImmediateCase::ALL {
        prove_and_extract_case(case).unwrap_or_else(|error| panic!("{}: {error:#}", case.label()));
    }
}
