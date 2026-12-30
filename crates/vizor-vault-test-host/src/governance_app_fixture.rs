//! Public recoverable SDK inputs for the existing signing-round app harness.

use std::{
    env, fs,
    path::{Path, PathBuf},
};

use anyhow::{Context, Result, ensure};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use vizor_vault_core::{
    governance::GovernanceContext, governance::PaddingOpening, governance::RealNoteOpening,
    governance::context_key, signing_account::SigningAccountContext,
    signing_round_verification as rounds, signing_round_verification::SigningPurpose,
    signing_round_verification::SigningRoundLimits, spend::SpendPolicy,
};
use vizor_vault_protocol::{
    Message, MessageKind, QrFrameEncoder,
    signing_round::{
        SigningRoundRequest, SigningRoundRequestReassembler, SigningRoundRequestReceiveStatus,
    },
};
use vizor_vault_store::{native_vault::VaultDraft, native_vault::VaultMaterial};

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
        let pairing = leak_bytes(fs::read(root.join("account-export.pb"))?);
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

fn current_pairing(f: &fixtures::Fixture) -> Result<vizor_vault_protocol::AccountExport> {
    material(f)?.account_export().map_err(debug_error)
}

fn current_pairing_bytes(f: &fixtures::Fixture) -> Result<zeroize::Zeroizing<Vec<u8>>> {
    Ok(Message::AccountExport(current_pairing(f)?).encode_zeroizing()?)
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
        let file_bytes = fs::read(path)?;
        ensure!(
            Some(file_bytes.len() as u64) == metadata["bytes"].as_u64(),
            "recoverable source size: {relative}"
        );
        ensure!(
            Some(sha256(&file_bytes).as_str()) == metadata["sha256"].as_str(),
            "recoverable source hash: {relative}"
        );
    }
    let scenarios = index["scenarios"]
        .as_array()
        .context("source scenario inventory")?;
    ensure!(scenarios.len() == 8, "recoverable scenario count");
    let mut bundle_count = 0usize;
    for scenario in scenarios {
        let label = scenario["scenario"].as_str().context("scenario label")?;
        for (field, filename) in [
            ("manifest", "manifest.json"),
            ("account_export", "account-export.pb"),
        ] {
            let key = format!("{label}/{filename}");
            let expected = files
                .get(&key)
                .with_context(|| format!("missing indexed file {key}"))?;
            ensure!(
                &scenario[field] == expected,
                "scenario {label} {field} descriptor diverges from top-level files inventory"
            );
        }
        let bundles = scenario["bundles"]
            .as_array()
            .with_context(|| format!("scenario {label} bundles"))?;
        bundle_count += bundles.len();
        for bundle in bundles {
            for field in ["governance_pczt", "reference_signature"] {
                let desc = &bundle[field];
                let rel = desc["path"]
                    .as_str()
                    .with_context(|| format!("scenario {label} {field} path"))?;
                let key = format!("{label}/{rel}");
                let expected = files
                    .get(&key)
                    .with_context(|| format!("missing indexed bundle file {key}"))?;
                ensure!(
                    desc["bytes"] == expected["bytes"] && desc["sha256"] == expected["sha256"],
                    "scenario {label} {field} descriptor diverges from top-level files inventory"
                );
            }
        }
    }
    ensure!(
        Some(bundle_count as u64) == index["bundle_count"].as_u64(),
        "recoverable bundle count"
    );
    if staged_recoverable_root().is_none() {
        for (f, old) in recoverable::FIXTURES.iter().zip(&fixtures::FIXTURES) {
            ensure!(
                f.signatures.len() == f.pczts.len() && old.signatures.len() == old.pczts.len(),
                "producer signature inventory"
            );
            let material = material(f)?;
            let authenticated_pairing = material.account_export().map_err(debug_error)?;
            let current = crate::current_account::encoded(f.pairing);
            let Message::AccountExport(captured_pairing) =
                Message::decode_for_kind(vizor_vault_protocol::MessageKind::Account, &current)?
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
        let mut encoder = QrFrameEncoder::for_signing_round_request(&request, 200)?;
        let frames = (0..encoder.fragment_count())
            .map(|_| encoder.next_frame())
            .collect::<Result<Vec<_>, _>>()?;
        ensure!(
            frames.len() <= 128
                && frames
                    .iter()
                    .all(|frame| frame.len() <= vizor_vault_protocol::MAX_QR_FRAME_BYTES),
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
        let account = current_pairing_bytes(f)?;
        let review_bytes = serde_json::to_vec_pretty(&review_json)?;
        let frame_bytes = serde_json::to_vec(&json!({
            "schema": "vault.signing-round-app-e2e-frames.v1", "message": "SigningRoundRequest",
            "kind": MessageKind::RoundRequest as u8,
            "fragmentDataBytes": 200, "frames": frames,
        }))?;
        for (name, bytes) in [
            ("account-export.pb", account.as_slice()),
            ("rounds/000-request.pb", request_bytes.as_slice()),
            ("rounds/000-response.pb", completed.canonical_response()),
            ("rounds/000-review.json", review_bytes.as_slice()),
            ("rounds/000-request-frames.json", frame_bytes.as_slice()),
        ] {
            fs::write(target.join(name), bytes)?;
            descriptors.push(json!({"path": format!("{case}/{name}"), "bytes": bytes.len(), "sha256": sha256(bytes)}));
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
            signature.pool == vizor_vault_protocol::PoolId::Ironwood && signature.action_index == 0,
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
                    signature.compact()?,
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
mod tests;
