//! Replay stored cases against the current signing and review rules.

use super::*;

pub(super) fn replay_cases(root: &Path) -> Result<()> {
    for case in CASES {
        let base = root.join(network_label(case.network)).join(case.directory);
        let pairing_bytes = fs::read(base.join("account-export.pb"))?;
        let Message::AccountExport(pairing) =
            Message::decode_for_kind(vizor_vault_protocol::MessageKind::Account, &pairing_bytes)?
        else {
            bail!("fixture pairing kind");
        };
        ensure!(
            Message::AccountExport(pairing.clone())
                .encode_zeroizing()?
                .as_slice()
                == pairing_bytes,
            "pairing canonical replay"
        );
        let material = public_material(case.network)?;
        let hidden = match case.identity {
            IdentityProfile::Base => None,
            IdentityProfile::NfkdHidden => Some(
                NativePassphrase::from_utf8("Café".as_bytes().to_vec().into())
                    .map_err(debug_error)?,
            ),
        };
        let (identity, expected_pairing, _) = selected_identity(&material, hidden.as_ref())?;
        validate_captured_account_identity(case.directory, &pairing, &expected_pairing)?;
        let count = if case.shape == CaseShape::Ordinary {
            1
        } else {
            2
        };
        let mut members = Vec::with_capacity(count);
        for i in 0..count {
            let original = fs::read(base.join(format!("members/{i:03}-original.pczt")))?;
            let signer = fs::read(base.join(format!("members/{i:03}-signer.pczt")))?;
            ensure!(
                signer_view_bytes(&original)? == signer,
                "original Compact continuity"
            );
            let request = SigningRoundRequest::decode(&fs::read(
                base.join(format!("rounds/{i:03}-request.pb")),
            )?)?;
            let child = request
                .children()
                .first()
                .context("fixture request child")?;
            ensure!(child.ordinal() == 0, "fixture local child ordinal");
            ensure!(child.request().pczt() == signer, "fixture request Compact");
            members.push(MemberCapture {
                original,
                signer,
                request: child.request().clone(),
            });
        }
        let protected = material.protected_payload().map_err(debug_error)?;
        let mut expected_member_audits = Vec::new();
        let mut expected_rounds = Vec::new();
        for i in 0..count {
            let req = SigningRoundRequest::decode(&fs::read(
                base.join(format!("rounds/{i:03}-request.pb")),
            )?)?;
            let current_req = round_request(case, &members, i)?;
            let response_bytes = fs::read(base.join(format!("rounds/{i:03}-response.pb")))?;
            let response = SigningRoundResponse::decode(&response_bytes)?;
            let prepared = identity
                .prepare_signing_request(
                    SpendPolicy::provisional(case.network),
                    current_req.clone(),
                    limits(),
                )
                .map_err(debug_error)?;
            let projection = prepared
                .response_projection(FRAGMENT_DATA_BYTES)
                .map_err(debug_error)?;
            ensure!(
                projection.fragment_count() <= MAX_PRIMARY_FRAGMENTS,
                "replay projected fragments"
            );
            let review_payload = prepared
                .encode_member_review_payload()
                .map_err(debug_error)?;
            let review_hashes = parse_member_review_hashes(&review_payload, &prepared)?;
            let member_reviews = prepared
                .member_reviews()
                .map(|(ordinal, review)| (ordinal, review.payment().expect("payment fixture")))
                .map(|(ordinal, review)| (ordinal, review.clone()))
                .collect::<Vec<_>>();
            let expected_aggregate = ReviewHash::new(*prepared.review().binding().as_bytes());
            let current_members = &members[i..=i];
            let expected_review =
                review_json(&prepared, &current_req, &review_hashes, current_members);
            let stored_review: Value = serde_json::from_slice(&fs::read(
                base.join(format!("rounds/{i:03}-review.json")),
            )?)?;
            ensure!(stored_review == expected_review, "replay review facts");
            ensure!(
                current_req == req,
                "current request differs from captured request"
            );
            let binding_request = &req;
            let binding_hashes = review_hashes.clone();
            let binding_aggregate = expected_aggregate;
            let expectations = ResponseExpectations {
                review_hashes: &binding_hashes,
                member_reviews: &member_reviews,
                pairing: &expected_pairing,
                aggregate: binding_aggregate,
            };
            verify_response(&members[i..=i], binding_request, &response, &expectations)?;
            let actual_encoder =
                QrFrameEncoder::for_signing_round_response(&response, FRAGMENT_DATA_BYTES)?;
            ensure!(
                actual_encoder.fragment_count() <= MAX_PRIMARY_FRAGMENTS,
                "replay actual fragments"
            );
            let expected_projection = json!({
                "fragmentDataBytes": FRAGMENT_DATA_BYTES,
                "projectedCanonicalBytes": projection.canonical_bytes(),
                "projectedPrimaryFragmentCount": projection.fragment_count(),
                "actualCanonicalBytes": response_bytes.len(),
                "actualPrimaryFragmentCount": actual_encoder.fragment_count(),
                "maximumPrimaryFragments": MAX_PRIMARY_FRAGMENTS,
            });
            let stored_projection: Value = serde_json::from_slice(&fs::read(
                base.join(format!("rounds/{i:03}-projection.json")),
            )?)?;
            ensure!(
                stored_projection == expected_projection,
                "replay response geometry"
            );
            expected_member_audits.extend(
                current_members
                    .iter()
                    .zip(&member_reviews)
                    .map(|(member, (ordinal, review))| member_audit_json(*ordinal, member, review)),
            );
            expected_rounds.push(json!({
                "requestIndex": i,
                "operationId": hex32(req.operation_id().as_bytes()),
                "requestDigest": hex32(req.round_digest().as_bytes()),
            }));

            // Independently revalidate and sign the selected public request again.
            // No previous response supplies authority for this completion.
            let observed = prepared.review().binding();
            let operation = prepared.approve(observed).map_err(debug_error)?;
            let lease = *operation.lease_bytes();
            let fresh =
                VaultMaterial::from_protected_payload_for_network(&protected[..], case.network)
                    .map_err(debug_error)?;
            let completed = match hidden.as_ref() {
                None => fresh
                    .finish_signing_round(operation, &lease)
                    .map_err(debug_error)?,
                Some(_) => {
                    let equivalent =
                        NativePassphrase::from_utf8("Cafe\u{301}".as_bytes().to_vec().into())
                            .map_err(debug_error)?;
                    fresh
                        .finish_signing_round_with_passphrase(operation, &lease, &equivalent)
                        .map_err(debug_error)?
                }
            };
            verify_completed(current_members, &current_req, &completed, &expectations)?;
        }
        let case_json: Value = serde_json::from_slice(&fs::read(base.join("case.json"))?)?;
        let expected_case = json!({
            "schema": "vizor-signing-round-verification-case-v1",
            "case": case.directory,
            "network": network_label(case.network),
            "identityProfile": case.identity.label(),
            "producer": match case.shape { CaseShape::Ordinary | CaseShape::Independent => "build_independent_batch_item_for_seed_and_network", CaseShape::OwnedTransparent => "build_separate_round_fixture" },
            "memberCount": count,
            "roundCount": count,
                "accountCommitment": hex32(pairing.account_commitment.as_bytes()),
                "rounds": expected_rounds,
            "members": expected_member_audits,
                "limits": limits_json(),
            "typedTransparentApplication": if case.shape == CaseShape::OwnedTransparent { "open_missing_preimage" } else { "not_applicable" },
            "originalAndSignerLabelsPreserved": true,
        });
        ensure!(case_json == expected_case, "replay case semantic fields");
    }
    Ok(())
}
