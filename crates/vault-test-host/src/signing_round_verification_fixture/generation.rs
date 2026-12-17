//! Build the public cases and write their files and checksums.

use super::*;
use crate::{
    fixture::build_independent_batch_item_for_seed_and_network,
    round_tex_fixture::build_owned_round_tex_fixture_for_seed_and_network,
};
use vault_protocol::{AccountCommitment, RequestId};

struct BuiltMembers {
    members: Vec<MemberCapture>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct FileDescriptor {
    path: String,
    bytes: usize,
    sha256: String,
    comparison: ComparisonClass,
}

pub(super) fn generate_tree(root: &Path) -> Result<()> {
    let mut descriptors = Vec::with_capacity(CASE_FILE_COUNT);
    for case in CASES {
        generate_case(root, case, &mut descriptors).with_context(|| {
            format!(
                "generate {}/{}",
                network_label(case.network),
                case.directory
            )
        })?;
    }
    descriptors.sort_by(|a, b| a.path.cmp(&b.path));
    ensure!(
        descriptors.len() == CASE_FILE_COUNT,
        "case descriptor count"
    );
    let mut sum_paths = expected_relative_paths()
        .into_iter()
        .filter(|path| path != "SHA256SUMS")
        .collect::<Vec<_>>();
    sum_paths.sort();
    ensure!(sum_paths.len() == SHA_ENTRY_COUNT, "checksum path count");
    let mut sums = String::new();
    for path in sum_paths {
        sums.push_str(&format!(
            "{}  {}\n",
            sha256_hex(&fs::read(root.join(&path))?),
            path
        ));
    }
    fs::write(root.join("SHA256SUMS"), sums)?;
    Ok(())
}

fn generate_case(root: &Path, case: CaseSpec, descriptors: &mut Vec<FileDescriptor>) -> Result<()> {
    let material = public_material(case.network)?;
    let hidden = match case.identity {
        IdentityProfile::Base => None,
        IdentityProfile::NfkdHidden => Some(
            NativePassphrase::from_utf8("Café".as_bytes().to_vec().into()).map_err(debug_error)?,
        ),
    };
    let (identity, pairing, seed) = selected_identity(&material, hidden.as_ref())?;
    let built = build_members(
        case,
        &seed,
        identity
            .account_export()
            .map_err(debug_error)?
            .account_commitment,
    )?;
    let members = built.members;
    let base = PathBuf::from(network_label(case.network)).join(case.directory);
    let case_root = root.join(&base);
    fs::create_dir_all(case_root.join("members"))?;
    fs::create_dir_all(case_root.join("rounds"))?;
    let pairing_bytes = Message::AccountExport(pairing.clone()).encode()?;
    write_case_file(
        root,
        &base.join("account-export.cbor"),
        &pairing_bytes,
        ComparisonClass::ExactBytes,
        descriptors,
    )?;
    for (index, member) in members.iter().enumerate() {
        write_case_file(
            root,
            &base.join(format!("members/{index:03}-original.pczt")),
            &member.original,
            ComparisonClass::RandomizedBoundAndVerified,
            descriptors,
        )?;
        write_case_file(
            root,
            &base.join(format!("members/{index:03}-signer.pczt")),
            &member.signer,
            ComparisonClass::RandomizedBoundAndVerified,
            descriptors,
        )?;
    }
    let protected = material.protected_payload().map_err(debug_error)?;
    let round_count = members.len();
    let mut round_summaries = Vec::new();
    let mut member_audits = Vec::new();
    for round_index in 0..round_count {
        let request = round_request(case, &members, round_index)?;
        let prepared = identity
            .prepare_signing_request(
                SpendPolicy::provisional(case.network),
                request.clone(),
                limits(),
            )
            .map_err(debug_error)?;
        let projection = prepared
            .response_projection(FRAGMENT_DATA_BYTES)
            .map_err(debug_error)?;
        ensure!(
            projection.fragment_count() <= MAX_PRIMARY_FRAGMENTS,
            "projected response fragment count"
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
        let current_members = &members[round_index..=round_index];
        let review_json = review_json(&prepared, &request, &review_hashes, current_members);
        let expected_aggregate = ReviewHash::new(*prepared.review().binding().as_bytes());
        let observed = prepared.review().binding();
        let operation = prepared.approve(observed).map_err(debug_error)?;
        let lease = *operation.lease_bytes();
        let fresh = VaultMaterial::from_protected_payload_for_network(&protected[..], case.network)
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
        let expectations = ResponseExpectations {
            review_hashes: &review_hashes,
            member_reviews: &member_reviews,
            pairing: &pairing,
            aggregate: expected_aggregate,
        };
        verify_completed(current_members, &request, &completed, &expectations)?;
        member_audits.extend(
            current_members
                .iter()
                .zip(&member_reviews)
                .map(|(member, (ordinal, review))| member_audit_json(*ordinal, member, review)),
        );
        let actual_encoder = UrFragmentEncoder::for_signing_round_response(
            completed.response(),
            FRAGMENT_DATA_BYTES,
        )?;
        ensure!(
            actual_encoder.fragment_count() <= MAX_PRIMARY_FRAGMENTS,
            "actual response fragment count"
        );
        let projection_json = json!({
            "fragmentDataBytes": FRAGMENT_DATA_BYTES,
            "projectedCanonicalBytes": projection.canonical_bytes(),
            "projectedPrimaryFragmentCount": projection.fragment_count(),
            "actualCanonicalBytes": completed.canonical_response().len(),
            "actualPrimaryFragmentCount": actual_encoder.fragment_count(),
            "maximumPrimaryFragments": MAX_PRIMARY_FRAGMENTS,
        });
        write_case_file(
            root,
            &base.join(format!("rounds/{round_index:03}-request.cbor")),
            &request.encode()?,
            ComparisonClass::RandomizedBoundAndVerified,
            descriptors,
        )?;
        write_case_file(
            root,
            &base.join(format!("rounds/{round_index:03}-response.cbor")),
            completed.canonical_response(),
            ComparisonClass::RandomizedBoundAndVerified,
            descriptors,
        )?;
        write_case_json(
            root,
            &base.join(format!("rounds/{round_index:03}-review.json")),
            &review_json,
            ComparisonClass::RandomizedBoundAndVerified,
            descriptors,
        )?;
        write_case_json(
            root,
            &base.join(format!("rounds/{round_index:03}-projection.json")),
            &projection_json,
            ComparisonClass::RandomizedBoundAndVerified,
            descriptors,
        )?;
        round_summaries.push(json!({"requestIndex": round_index, "operationId": hex32(request.operation_id().as_bytes()), "requestDigest": hex32(request.round_digest().as_bytes())}));
    }
    let case_json = json!({
        "schema": "vizor-signing-round-verification-case-v1",
        "case": case.directory,
        "network": network_label(case.network),
        "identityProfile": case.identity.label(),
        "producer": match case.shape { CaseShape::Ordinary | CaseShape::Independent => "build_independent_batch_item_for_seed_and_network", CaseShape::OwnedTransparent => "build_owned_round_tex_fixture_for_seed_and_network" },
        "memberCount": members.len(), "roundCount": round_count,
        "accountCommitment": hex32(pairing.account_commitment.as_bytes()),
        "rounds": round_summaries,
        "members": member_audits,
        "limits": limits_json(),
        "typedTransparentApplication": if case.shape == CaseShape::OwnedTransparent { "open_missing_preimage" } else { "not_applicable" },
        "originalAndSignerLabelsPreserved": true,
    });
    write_case_json(
        root,
        &base.join("case.json"),
        &case_json,
        ComparisonClass::RandomizedBoundAndVerified,
        descriptors,
    )?;
    Ok(())
}

fn build_members(
    case: CaseSpec,
    seed: &[u8],
    commitment: AccountCommitment,
) -> Result<BuiltMembers> {
    let (originals, _source_dependency) = match case.shape {
        CaseShape::Ordinary => (
            vec![
                build_independent_batch_item_for_seed_and_network(seed, 0, true, case.network)?
                    .base_pczt,
            ],
            None,
        ),
        CaseShape::Independent => (
            (0..2)
                .map(|i| {
                    build_independent_batch_item_for_seed_and_network(seed, i, true, case.network)
                        .map(|v| v.base_pczt)
                })
                .collect::<Result<Vec<_>>>()?,
            None,
        ),
        CaseShape::OwnedTransparent => {
            let v = build_owned_round_tex_fixture_for_seed_and_network(seed, case.network)?;
            (
                vec![v.funding_pczt, v.payment_pczt],
                Some((v.ephemeral_output_index, v.payment_input_index)),
            )
        }
    };
    let members = originals
        .into_iter()
        .enumerate()
        .map(|(index, original)| {
            let signer = signer_view_bytes(&original)?;
            let request = SigningRequest::new(
                RequestId::new(id_bytes(case, index, b"request")),
                case.network,
                commitment,
                signer.clone(),
            )?;
            Ok(MemberCapture {
                original,
                signer,
                request,
            })
        })
        .collect::<Result<Vec<_>>>()?;
    Ok(BuiltMembers { members })
}

fn write_case_json(
    root: &Path,
    path: &Path,
    value: &Value,
    class: ComparisonClass,
    d: &mut Vec<FileDescriptor>,
) -> Result<()> {
    let bytes = serde_json::to_vec_pretty(value)?;
    write_case_file(root, path, &bytes, class, d)
}
fn write_case_file(
    root: &Path,
    path: &Path,
    bytes: &[u8],
    class: ComparisonClass,
    d: &mut Vec<FileDescriptor>,
) -> Result<()> {
    let full = root.join(path);
    if let Some(parent) = full.parent() {
        fs::create_dir_all(parent)?;
    }
    ensure!(!full.exists(), "case artifact already exists");
    fs::write(&full, bytes)?;
    ensure!(
        comparison_class_for_path(&path.to_string_lossy())? == class,
        "descriptor class disagrees with static map"
    );
    d.push(FileDescriptor {
        path: path.to_string_lossy().into_owned(),
        bytes: bytes.len(),
        sha256: sha256_hex(bytes),
        comparison: class,
    });
    Ok(())
}
