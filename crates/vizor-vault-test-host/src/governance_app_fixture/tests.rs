use super::*;

#[test]
fn dynamic_voting_response_verifies_originals_and_rejects_changed_mapping() {
    use crate::dynamic_voting_response::verify_dynamic_voting_response as verify;
    use vizor_vault_protocol::signing_round::{SigningRoundResponse, SigningRoundResponseItem};

    let directory = tempfile::tempdir().unwrap();
    let output = directory.path().join("public-app-cases");
    fs::create_dir(&output).unwrap();
    package(&output).unwrap();
    for (case, _) in CASES {
        let f = fixture(case).unwrap();
        let request = recoverable::request(f);
        let request_bytes = request.encode().unwrap();
        let response = fs::read(output.join(case).join("rounds/000-response.pb")).unwrap();
        let pairing = current_pairing_bytes(f).unwrap();
        let receipt = verify(&pairing, &request_bytes, &response, f.pczts).unwrap();
        assert!(receipt.get("syntheticOnly").is_none());
        assert_eq!(receipt["memberCount"], f.pczts.len());
        assert_eq!(receipt["signatureCount"], f.pczts.len());
        assert_eq!(receipt["requestSha256"], sha256(&request_bytes));
        assert_eq!(receipt["responseSha256"], sha256(&response));
        assert_eq!(receipt["originalPcztSha256"][0], sha256(f.pczts[0]));
        assert!(verify(&pairing, &request_bytes, b"", f.pczts).is_err());
        assert!(verify(&pairing, b"", &response, f.pczts).is_err());
        let mut changed_request = request_bytes.clone();
        *changed_request.last_mut().unwrap() ^= 1;
        assert!(verify(&pairing, &changed_request, &response, f.pczts).is_err());
        assert!(verify(&pairing, &request_bytes, &response, &[]).is_err());
        assert!(
            verify(
                recoverable::FIXTURES[0].pairing,
                &request_bytes,
                &response,
                f.pczts
            )
            .is_err()
        );
        assert!(
            verify(
                fixtures::FIXTURES[4].pairing,
                &request_bytes,
                &response,
                f.pczts
            )
            .is_err()
        );
        assert!(
            verify(
                fixtures::FIXTURES[0].pairing,
                &request_bytes,
                &response,
                f.pczts
            )
            .is_err()
        );

        let decoded = SigningRoundResponse::decode(&response).unwrap();
        let children = decoded
            .children()
            .iter()
            .enumerate()
            .map(|(ordinal, child)| {
                let mut item = child.signatures().to_vec();
                if ordinal == 0 {
                    item[0].signature[0] ^= 1;
                }
                SigningRoundResponseItem::new(item)
            })
            .collect();
        let changed =
            SigningRoundResponse::new(&request, decoded.aggregate_review_hash(), children)
                .unwrap()
                .encode()
                .unwrap();
        assert!(verify(&pairing, &request_bytes, &changed, f.pczts).is_err());

        let misplaced = decoded
            .children()
            .iter()
            .map(|child| {
                let mut item = child.signatures().to_vec();
                item[0].action_index = 1;
                SigningRoundResponseItem::new(item)
            })
            .collect();
        let misplaced =
            SigningRoundResponse::new(&request, decoded.aggregate_review_hash(), misplaced)
                .unwrap()
                .encode()
                .unwrap();
        assert!(verify(&pairing, &request_bytes, &misplaced, f.pczts).is_err());

        let mut changed_original = f.pczts[0].to_vec();
        changed_original[0] ^= 1;
        let mut originals = f.pczts.to_vec();
        originals[0] = &changed_original;
        assert!(verify(&pairing, &request_bytes, &response, &originals).is_err());
        let other = fixture(if case == "voting-single" {
            "voting-multi"
        } else {
            "voting-single"
        })
        .unwrap();
        originals[0] = other.pczts[0];
        assert!(verify(&pairing, &request_bytes, &response, &originals).is_err());

        // A valid signature binds transaction effects, not every metadata byte.
        // Final orchestration must compare these hashes with native export.
        let metadata_changed =
            pczt::roles::updater::Updater::new(pczt::Pczt::parse(f.pczts[0]).unwrap())
                .update_global_with(|mut global| {
                    global.set_proprietary("host:non-signing-metadata".into(), vec![1]);
                })
                .finish()
                .serialize()
                .unwrap();
        originals[0] = &metadata_changed;
        let metadata_receipt = verify(&pairing, &request_bytes, &response, &originals).unwrap();
        assert_ne!(
            receipt["originalPcztSha256"][0],
            metadata_receipt["originalPcztSha256"][0]
        );
        if f.pczts.len() == 2 {
            assert!(verify(&pairing, &request_bytes, &response, &f.pczts[..1]).is_err());
            assert!(
                verify(
                    &pairing,
                    &request_bytes,
                    &response,
                    &[f.pczts[1], f.pczts[0]]
                )
                .is_err()
            );
            assert!(
                verify(
                    &pairing,
                    &request_bytes,
                    &response,
                    &[f.pczts[0], f.pczts[0]]
                )
                .is_err()
            );
        }
    }
}

#[test]
fn dynamic_voting_response_rejects_oversized_capture_inputs() {
    use crate::dynamic_voting_response::verify_dynamic_voting_response as verify;
    let f = fixture("voting-single").unwrap();
    let request = recoverable::request(f).encode().unwrap();
    assert!(verify(&vec![0; 2049], &request, b"", f.pczts).is_err());
    assert!(verify(f.pairing, &vec![0; 64 * 1024 + 1], b"", f.pczts).is_err());
    assert!(verify(f.pairing, &request, &vec![0; 64 * 1024 + 1], f.pczts).is_err());
    let oversized = vec![0; vizor_vault_protocol::MAX_PCZT_BYTES + 1];
    assert!(verify(f.pairing, &request, b"", &[&oversized]).is_err());
    assert!(verify(f.pairing, &request, b"", &[f.pczts[0]; 3]).is_err());
}

#[test]
fn dynamic_voting_response_rejects_payment_continuation_and_wrong_kinds() {
    use crate::dynamic_voting_response::verify_dynamic_voting_response as verify;
    let root =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/signing-round-v1/testnet");
    let ordinary = root.join("base-ordinary-ironwood");
    let pairing = fs::read(ordinary.join("account-export.pb")).unwrap();
    let request = fs::read(ordinary.join("rounds/000-request.pb")).unwrap();
    let response = fs::read(ordinary.join("rounds/000-response.pb")).unwrap();
    let original = fs::read(ordinary.join("members/000-original.pczt")).unwrap();
    assert!(verify(&pairing, &request, &response, &[&original]).is_err());
    let continuation =
        fs::read(root.join("base-independent-two-round/rounds/001-request.pb")).unwrap();
    assert!(verify(&pairing, &continuation, &response, &[&original]).is_err());
    assert!(verify(&request, &request, &response, &[&original]).is_err());
}

#[test]
fn app_packages_recoverable_single_and_multiple_members_and_rejects_changed_signatures() {
    let directory = tempfile::tempdir().unwrap();
    let output = package(directory.path()).unwrap();
    let expected = CASES
        .iter()
        .flat_map(|(case, _)| {
            [
                "account-export.pb",
                "rounds/000-request.pb",
                "rounds/000-response.pb",
                "rounds/000-review.json",
                "rounds/000-request-frames.json",
            ]
            .map(move |name| format!("{case}/{name}"))
        })
        .collect::<std::collections::BTreeSet<_>>();
    let actual = output
        .iter()
        .map(|file| file["path"].as_str().unwrap().to_owned())
        .collect::<std::collections::BTreeSet<_>>();
    assert_eq!(actual, expected);
    assert_eq!(output.len(), expected.len());
    assert_eq!(output.len(), 10);
    for file in &output {
        let bytes = fs::read(directory.path().join(file["path"].as_str().unwrap())).unwrap();
        assert_eq!(file["bytes"], bytes.len());
        assert_eq!(file["sha256"], sha256(&bytes));
    }
    for (case, _) in CASES {
        let path = directory.path().join(case).join("rounds/000-response.pb");
        let bytes = fs::read(path).unwrap();
        let receipt = verify_response(case, &bytes).unwrap();
        assert_eq!(
            receipt.child_count,
            if case == "voting-single" { 1 } else { 2 }
        );
        let response =
            vizor_vault_protocol::signing_round::SigningRoundResponse::decode(&bytes).unwrap();
        let request = recoverable::request(fixture(case).unwrap());
        let children = response
            .children()
            .iter()
            .enumerate()
            .map(|(index, child)| {
                let mut item = child.signatures().to_vec();
                if index == 0 {
                    item[0].signature[0] ^= 1;
                }
                vizor_vault_protocol::signing_round::SigningRoundResponseItem::new(item)
            })
            .collect();
        let changed = vizor_vault_protocol::signing_round::SigningRoundResponse::new(
            &request,
            response.aggregate_review_hash(),
            children,
        )
        .unwrap()
        .encode()
        .unwrap();
        assert!(verify_response(case, &changed).is_err());
    }
}
