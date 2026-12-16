//! Public recoverable SDK inputs for the existing signing-round app harness.

use std::{
    env, fs,
    path::{Path, PathBuf},
};

use anyhow::{Context, Result, ensure};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use vault_core::{
    governance::GovernanceContext, governance::PaddingOpening, governance::RealNoteOpening,
    governance::context_key, signing_account::SigningAccountContext,
    signing_round_verification as rounds, signing_round_verification::SigningPurpose,
    signing_round_verification::SigningRoundLimits, spend::SpendPolicy,
};
use vault_protocol::{
    Message, UrFragmentEncoder, UrMessageType,
    signing_round::{
        SigningRoundRequest, SigningRoundRequestReassembler, SigningRoundRequestReceiveStatus,
    },
};
use vault_store::{native_vault::VaultDraft, native_vault::VaultMaterial};

use crate::{
    native_producer_corpus::validate_captured_account_identity,
    signing_round_verification_fixture::CapturedSigningRoundVerification,
};

#[path = "../../test-support/governance/governance_fixture.rs"]
mod fixtures;
#[path = "../../test-support/governance/governance_recoverable_fixture.rs"]
mod recoverable;
#[path = "../../test-support/governance/governance.rs"]
mod support;
#[path = "../../test-support/governance/tx1_profile_fixture.rs"]
pub mod tx1_profile;

pub const CASES: [(&str, usize); 2] = [("voting-single", 4), ("voting-multi", 6)];
fn limits() -> SigningRoundLimits {
    SigningRoundLimits::new(64, 4096, 64, 256 * 1024, 64).unwrap()
}

fn fixture(case: &str) -> Result<&'static fixtures::Fixture> {
    let (_, index) = CASES
        .iter()
        .find(|(name, _)| *name == case)
        .context("unsupported recoverable voting app case")?;
    if let Some(root) = staged_recoverable_root() {
        let name = match *index {
            4 => "testnet-1-notes",
            6 => "testnet-6-notes",
            _ => anyhow::bail!("unsupported staged voting fixture index"),
        };
        let root = root.join(name);
        let manifest = leak_string(fs::read_to_string(root.join("manifest.json"))?);
        let pairing = leak_bytes(fs::read(root.join("account-export.cbor"))?);
        let member_count = if *index == 6 { 2 } else { 1 };
        let mut pczts = Vec::with_capacity(member_count);
        let mut signatures = Vec::with_capacity(member_count);
        for member in 0..member_count {
            pczts.push(leak_bytes(fs::read(
                root.join(format!("bundle-{member}.pczt")),
            )?));
            signatures.push(leak_bytes(fs::read(
                root.join(format!("bundle-{member}-reference-signature.bin")),
            )?));
        }
        return Ok(Box::leak(Box::new(fixtures::Fixture {
            manifest,
            pairing,
            pczts: Box::leak(pczts.into_boxed_slice()),
            signatures: Box::leak(signatures.into_boxed_slice()),
        })));
    }
    Ok(&recoverable::FIXTURES[*index])
}

fn staged_recoverable_root() -> Option<PathBuf> {
    env::var_os("VAULT_PROTOCOL_V1_STAGED_ROOT")
        .map(|root| PathBuf::from(root).join("fixtures/governance-bip39-v1"))
}

fn recoverable_root() -> PathBuf {
    staged_recoverable_root().unwrap_or_else(|| {
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/governance-bip39-v1")
    })
}

fn leak_bytes(bytes: Vec<u8>) -> &'static [u8] {
    Box::leak(bytes.into_boxed_slice())
}

fn leak_string(text: String) -> &'static str {
    Box::leak(text.into_boxed_str())
}

fn material(f: &fixtures::Fixture) -> Result<VaultMaterial> {
    let mut words = [0; 24];
    words[23] = 102;
    VaultDraft::restore_for_network(&words, fixtures::account(f).account_export().network)
        .and_then(VaultDraft::complete_restore)
        .map_err(|error| anyhow::anyhow!("public voting restoration: {error:?}"))
}

fn current_pairing(f: &fixtures::Fixture) -> Result<vault_protocol::AccountExport> {
    material(f)?.account_export().map_err(debug_error)
}

fn current_pairing_bytes(f: &fixtures::Fixture) -> Result<Vec<u8>> {
    Ok(Message::AccountExport(current_pairing(f)?).encode()?)
}

fn verify_source() -> Result<String> {
    let root = recoverable_root();
    let bytes = fs::read(root.join("SOURCE_INDEX.json"))?;
    let source_index_sha256 = sha256(&bytes);
    let index: Value = serde_json::from_slice(&bytes)?;
    let files = index["files"]
        .as_object()
        .context("source file inventory")?;
    ensure!(files.len() == 40, "recoverable source file count");
    for (relative, metadata) in files {
        let relative_path = Path::new(relative);
        ensure!(
            relative_path
                .components()
                .all(|part| matches!(part, std::path::Component::Normal(_))),
            "source path is not relative"
        );
        let path = root.join(relative_path);
        ensure!(
            fs::symlink_metadata(&path)?.file_type().is_file(),
            "source is not a regular file"
        );
        ensure!(
            Some(sha256(&fs::read(path)?).as_str()) == metadata["sha256"].as_str(),
            "recoverable source hash: {relative}"
        );
    }
    if staged_recoverable_root().is_none() {
        for (f, old) in recoverable::FIXTURES.iter().zip(&fixtures::FIXTURES) {
            ensure!(
                f.signatures.len() == f.pczts.len() && old.signatures.len() == old.pczts.len(),
                "producer signature inventory"
            );
            let material = material(f)?;
            let authenticated_pairing = material.account_export().map_err(debug_error)?;
            let current = crate::current_account::encoded(f.pairing);
            let Message::AccountExport(captured_pairing) = Message::decode_for_ur_type(
                vault_protocol::UrMessageType::Account.as_str(),
                &current,
            )?
            else {
                anyhow::bail!("recoverable pairing has the wrong message kind")
            };
            ensure!(
                Message::AccountExport(captured_pairing.clone()).encode()? == current,
                "recoverable pairing is not canonical"
            );
            validate_captured_account_identity(
                "recoverable voting",
                &captured_pairing,
                &authenticated_pairing,
            )?;
            ensure!(
                f.pairing != old.pairing,
                "raw-seed identity was relabeled as recoverable"
            );
        }
    }
    Ok(source_index_sha256)
}

/// Adds only the two recoverable voting cases to an absent fixture staging root.
pub fn package(output: &Path) -> Result<Vec<Value>> {
    let source_index_sha256 = verify_source()?;
    let mut descriptors = Vec::new();
    for (case, _) in CASES {
        let f = fixture(case)?;
        let request = recoverable::request(f);
        let material = material(f)?;
        let identity = material.process_viewing_identity().map_err(debug_error)?;
        let policy = SpendPolicy::provisional(request.network());
        let prepared = identity
            .prepare_signing_request(policy, request.clone(), limits())
            .map_err(debug_error)?;
        ensure!(
            prepared.review().purpose() == SigningPurpose::VotingDelegation,
            "fixture voting purpose"
        );
        let voting = prepared
            .review()
            .voting_delegation()
            .context("voting review")?;
        let review_json = json!({
            "schema": "vault.recoverable-voting-app-review.v1",
            "sourceIndexSha256": source_index_sha256,
            "roundName": voting.round_name,
            "snapshotHeight": voting.snapshot_height,
            "delegatedAmountZat": voting.delegated_amount_zat,
            "rawAmountZat": voting.raw_amount_zat,
            "ballotCount": voting.ballot_count,
            "hotkeyAddress": voting.hotkey_address,
            "memberCount": request.children().len(),
            "memberDelegatedAmountsZat": prepared.member_reviews().map(|(_, review)| {
                review.voting_delegation().expect("voting member").delegated_amount_zat
            }).collect::<Vec<_>>(),
            "feeZat": prepared.review().fee_zat(),
            "totalLeavingZat": prepared.review().total_leaving_zat(),
        });
        let binding = prepared.review().binding();
        let operation = prepared.approve(binding).map_err(debug_error)?;
        let lease = *operation.lease_bytes();
        let completed = material
            .finish_signing_round(operation, &lease)
            .map_err(debug_error)?;
        verify_response(case, completed.canonical_response())?;
        let request_bytes = request.encode()?;
        let mut encoder = UrFragmentEncoder::for_signing_round_request(&request, 200)?;
        let frames = (0..encoder.fragment_count())
            .map(|_| encoder.next_fragment())
            .collect::<Result<Vec<_>, _>>()?;
        ensure!(
            frames.len() <= 128 && frames.iter().all(|frame| frame.len() <= 4096),
            "voting request transport bound"
        );
        let mut receiver = SigningRoundRequestReassembler::new();
        let mut received = None;
        for (index, frame) in frames.iter().enumerate() {
            match receiver.receive(frame, std::time::Duration::from_millis(index as u64))? {
                SigningRoundRequestReceiveStatus::Pending { .. } => {}
                SigningRoundRequestReceiveStatus::Duplicate { .. } => {
                    anyhow::bail!("duplicate primary voting frame")
                }
                SigningRoundRequestReceiveStatus::Complete(value) => {
                    ensure!(
                        index + 1 == frames.len() && received.is_none(),
                        "voting frame completion order"
                    );
                    received = Some(*value);
                }
            }
        }
        ensure!(
            received.as_ref() == Some(&request),
            "voting request frame correspondence"
        );
        let target = output.join(case);
        ensure!(!target.exists(), "voting fixture destination exists");
        fs::create_dir(&target)?;
        fs::create_dir(target.join("rounds"))?;
        for (name, bytes) in [
            ("account-export.cbor", current_pairing_bytes(f)?),
            ("rounds/000-request.cbor", request_bytes),
            (
                "rounds/000-response.cbor",
                completed.canonical_response().to_vec(),
            ),
            (
                "rounds/000-review.json",
                serde_json::to_vec_pretty(&review_json)?,
            ),
            (
                "rounds/000-request-frames.json",
                serde_json::to_vec_pretty(&json!({
                    "schema": "vault.signing-round-app-e2e-frames.v1", "message": "SigningRoundRequest",
                    "urType": UrMessageType::RoundRequest.as_str(),
                    "fragmentDataBytes": 200, "frames": frames,
                }))?,
            ),
        ] {
            fs::write(target.join(name), &bytes)?;
            descriptors.push(json!({"path": format!("{case}/{name}"), "bytes": bytes.len(), "sha256": sha256(&bytes)}));
        }
    }
    Ok(descriptors)
}

/// Checks complete native signatures against exact requests and original SDK PCZTs.
pub fn verify_response(case: &str, response: &[u8]) -> Result<CapturedSigningRoundVerification> {
    verify_source()?;
    let f = fixture(case)?;
    let request: SigningRoundRequest = recoverable::request(f);
    let context = fixtures::account(f);
    let prepared = rounds::prepare_request(
        &context,
        SpendPolicy::provisional(request.network()),
        request,
        limits(),
    )
    .map_err(debug_error)?;
    let verified = prepared.verify_response(response).map_err(debug_error)?;
    for (index, child) in verified.response().children().iter().enumerate() {
        ensure!(child.signatures().len() == 1, "voting positional response");
        let signature = &child.signatures()[0];
        ensure!(
            signature.pool == vault_protocol::PoolId::Ironwood && signature.action_index == 0,
            "voting signature location"
        );
        let mut original = pczt::roles::signer::Signer::new(
            pczt::Pczt::parse(f.pczts[index]).map_err(debug_error)?,
        )
        .map_err(debug_error)?;
        original
            .apply_orchard_spend_auth_signature(
                &pczt::roles::signer::SpendAuthSignature::from_parts(
                    orchard::ValuePool::Ironwood,
                    0,
                    signature.signature,
                ),
            )
            .map_err(debug_error)?;
    }
    Ok(CapturedSigningRoundVerification {
        case: case.to_owned(),
        round_index: 0,
        response_sha256: sha256(response),
        child_count: f.pczts.len(),
        signature_count: f.pczts.len(),
    })
}

fn sha256(bytes: &[u8]) -> String {
    format!("{:x}", Sha256::digest(bytes))
}
fn debug_error(error: impl std::fmt::Debug) -> anyhow::Error {
    anyhow::anyhow!("{error:?}")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dynamic_voting_response_verifies_originals_and_rejects_changed_mapping() {
        use crate::dynamic_voting_response::verify_dynamic_voting_response as verify;
        use vault_protocol::signing_round::{SigningRoundResponse, SigningRoundResponseItem};

        let directory = tempfile::tempdir().unwrap();
        let output = directory.path().join("public-app-cases");
        fs::create_dir(&output).unwrap();
        package(&output).unwrap();
        for (case, _) in CASES {
            let f = fixture(case).unwrap();
            let request = recoverable::request(f);
            let request_bytes = request.encode().unwrap();
            let response = fs::read(output.join(case).join("rounds/000-response.cbor")).unwrap();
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
        let oversized = vec![0; vault_protocol::MAX_PCZT_BYTES + 1];
        assert!(verify(f.pairing, &request, b"", &[&oversized]).is_err());
        assert!(verify(f.pairing, &request, b"", &[f.pczts[0]; 3]).is_err());
    }

    #[test]
    fn dynamic_voting_response_rejects_payment_continuation_and_wrong_kinds() {
        use crate::dynamic_voting_response::verify_dynamic_voting_response as verify;
        let root =
            Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/signing-round-v1/testnet");
        let ordinary = root.join("base-ordinary-ironwood");
        let pairing = fs::read(ordinary.join("account-export.cbor")).unwrap();
        let request = fs::read(ordinary.join("rounds/000-request.cbor")).unwrap();
        let response = fs::read(ordinary.join("rounds/000-response.cbor")).unwrap();
        let original = fs::read(ordinary.join("members/000-original.pczt")).unwrap();
        assert!(verify(&pairing, &request, &response, &[&original]).is_err());
        let continuation =
            fs::read(root.join("base-independent-two-round/rounds/001-request.cbor")).unwrap();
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
                    "account-export.cbor",
                    "rounds/000-request.cbor",
                    "rounds/000-response.cbor",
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
            let path = directory.path().join(case).join("rounds/000-response.cbor");
            let bytes = fs::read(path).unwrap();
            let receipt = verify_response(case, &bytes).unwrap();
            assert_eq!(
                receipt.child_count,
                if case == "voting-single" { 1 } else { 2 }
            );
            let response =
                vault_protocol::signing_round::SigningRoundResponse::decode(&bytes).unwrap();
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
                    vault_protocol::signing_round::SigningRoundResponseItem::new(item)
                })
                .collect();
            let changed = vault_protocol::signing_round::SigningRoundResponse::new(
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
}
