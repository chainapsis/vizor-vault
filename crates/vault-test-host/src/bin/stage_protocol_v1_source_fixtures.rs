//! Host-only transition for retained public source artifacts.
//!
//! This binary reads the unreleased pre-v1 fixture envelopes only to preserve
//! their public PCZT, proof, signature, and transaction evidence. It emits
//! exclusively protocol-v1 account, request, and response maps and is never
//! linked into the SDK, Vault, or Companion.

use std::{
    fs,
    path::{Path, PathBuf},
};

use anyhow::{Context, Result, bail, ensure};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use vault_core::native_vault::{VaultDraft, VaultMaterial};
use vault_core::{
    AccountContext, Policy,
    multiple_recipient::{MultipleRecipientPolicy, validate_multiple_recipient_signing_request},
    validate_signing_request,
};
use vault_protocol::{
    AccountCommitment, AccountExport, ActionSignature, Message, NetworkId, PoolId, RequestId,
    ReviewHash, SeedFingerprint, SigningRequest, SigningResponse, UrMessageType,
};
use zcash_address::unified::{Encoding, Fvk, Ufvk};
use zcash_keys::keys::{UnifiedFullViewingKey, UnifiedSpendingKey};
use zcash_protocol::consensus::{Network, Parameters};
use zip32::AccountId;

use vault_test_host::finalization::verify_and_finalize;

const NATIVE_CORPUS: &str = "fixtures/native-producer-roundtrip";
const APPROVED_SCHEDULE: &str = "fixtures/approved-schedule-producer";
const GOVERNANCE_BIP39: &str = "crates/vault-core/tests/fixtures/governance-bip39-v1";
const GOVERNANCE_RAW: &str = "crates/vault-core/tests/fixtures/governance-v3";
const NATIVE_IMMEDIATE: &str = "fixtures/native-immediate-producer";
const ORDINARY_SEND: &str = "fixtures/ordinary-send";
const MULTIPLE_RECIPIENT: &str = "fixtures/multiple-recipient";

fn main() -> Result<()> {
    let mut args = std::env::args_os().skip(1);
    let first = args.next().context(
        "usage: stage_protocol_v1_source_fixtures [--supported-single-families] <source-root> <fresh-destination>",
    )?;
    let supported_single_families_only = first == "--supported-single-families";
    let source_root = if supported_single_families_only {
        args.next()
    } else {
        Some(first)
    }
        .map(PathBuf::from)
        .context(
            "usage: stage_protocol_v1_source_fixtures [--supported-single-families] <source-root> <fresh-destination>",
        )?;
    let destination = args
        .next()
        .map(PathBuf::from)
        .context(
            "usage: stage_protocol_v1_source_fixtures [--supported-single-families] <source-root> <fresh-destination>",
        )?;
    ensure!(
        args.next().is_none(),
        "usage: stage_protocol_v1_source_fixtures [--supported-single-families] <source-root> <fresh-destination>"
    );
    ensure!(!destination.exists(), "destination already exists");
    fs::create_dir(&destination)?;

    currentize_retained_single_families(&source_root, &destination)?;
    if supported_single_families_only {
        return Ok(());
    }
    currentize_native_corpus(&source_root, &destination)?;
    currentize_approved_schedule(&source_root, &destination)?;
    currentize_governance_bip39(&source_root, &destination)?;
    currentize_governance_raw(&source_root, &destination)?;
    currentize_native_immediate(&source_root, &destination)?;
    Ok(())
}

/// Rewraps the two live pre-release single-request families without rebuilding
/// their PCZT, proof, signatures, or finalized transaction. The old envelopes
/// are read only by this transition binary; all emitted wire values are v1
/// maps bound to the canonical Orchard + P2PKH account for the same public
/// seed.
fn currentize_retained_single_families(source_root: &Path, destination: &Path) -> Result<()> {
    currentize_retained_single_family(source_root, destination, ORDINARY_SEND, false)?;
    currentize_retained_single_family(source_root, destination, MULTIPLE_RECIPIENT, true)
}

fn currentize_retained_single_family(
    source_root: &Path,
    destination: &Path,
    relative: &str,
    multiple_recipient: bool,
) -> Result<()> {
    let source = source_root.join(relative);
    let target = destination.join(relative);
    let immutable_names = ["base.pczt", "signer-view.pczt", "proven.pczt", "final.tx"];
    let mut immutable_source = Vec::with_capacity(immutable_names.len());
    for name in immutable_names {
        immutable_source.push((name, Sha256::digest(fs::read(source.join(name))?)));
    }
    copy_tree(&source, &target)?;

    let mut manifest = read_json(&target.join("manifest.json"))?;
    let old_account_hex = if multiple_recipient {
        manifest["bindings"]["account_commitment"]
            .as_str()
            .context("multiple-recipient account commitment")?
    } else {
        manifest["account_commitment"]
            .as_str()
            .context("ordinary account commitment")?
    };
    let old_account = AccountCommitment::new(
        hex::decode(old_account_hex)?
            .try_into()
            .map_err(|_| anyhow::anyhow!("retained account commitment length"))?,
    );
    let seed_hex = if multiple_recipient {
        manifest["synthetic_sender_seed_hex"]
            .as_str()
            .context("multiple-recipient public seed")?
    } else {
        "5353535353535353535353535353535353535353535353535353535353535353"
    };
    let seed = hex::decode(seed_hex)?;
    ensure!(
        seed == vec![0x53; 32],
        "retained family public seed changed"
    );
    let (account, account_bytes) = raw_seed_account(NetworkId::Testnet, &seed)?;
    verify_legacy_single_account(
        relative,
        &fs::read(target.join("account-export.cbor"))?,
        old_account,
        &seed,
        &account,
    )?;

    let old_request = decode_legacy_signing_request(&fs::read(target.join("request.cbor"))?)?;
    ensure!(
        old_request.account_commitment == old_account,
        "retained request account differs"
    );
    ensure!(
        old_request.network == NetworkId::Testnet,
        "retained request network changed"
    );
    let request = SigningRequest::new(
        old_request.request_id,
        old_request.network,
        account.account_commitment,
        old_request.pczt.clone(),
    )?;
    let account_context = AccountContext::from_account_export(&account)?;
    let (review_bytes, review_hash) = if multiple_recipient {
        let validated = validate_multiple_recipient_signing_request(
            MultipleRecipientPolicy::bounded(NetworkId::Testnet),
            &request,
            &account_context,
        )?;
        (
            serde_json::to_vec_pretty(validated.review())?,
            *validated.review_hash(),
        )
    } else {
        let validated = validate_signing_request(
            Policy::nu6_3(NetworkId::Testnet),
            &request,
            &account_context,
        )?;
        (
            serde_json::to_vec_pretty(validated.review())?,
            *validated.review_hash(),
        )
    };
    let old_response = decode_legacy_signing_response(&fs::read(target.join("response.cbor"))?)?;
    let old_review_hash = old_response.review_hash;
    ensure!(
        old_response.request_id == old_request.request_id
            && old_response.account_commitment == old_account
            && old_response.request_digest == old_request.request_digest,
        "retained response binding differs"
    );
    let response = current_signing_response(
        old_response,
        &old_request,
        &request,
        old_review_hash,
        review_hash,
        old_account,
        account.account_commitment,
    )?;
    let request_bytes = Message::SigningRequest(request.clone()).encode()?;
    let response_bytes = Message::SigningResponse(response.clone()).encode()?;
    let finalized = verify_and_finalize(
        &fs::read(target.join("proven.pczt"))?,
        &request,
        review_hash,
        &response,
    )?;
    let retained_final = fs::read(target.join("final.tx"))?;
    let expected_effect = if multiple_recipient {
        manifest["bindings"]["effect_hash"]
            .as_str()
            .context("multiple-recipient effect hash")?
    } else {
        manifest["effect_hash"]
            .as_str()
            .context("ordinary effect hash")?
    };
    ensure!(
        hex::encode(finalized.txid) == expected_effect,
        "retained transaction effect changed for {relative}"
    );
    // The retained transaction is an immutable producer artifact. The current
    // finalizer may serialize the same signed transaction differently; prove
    // the original file is still present and leave its bytes untouched.
    ensure!(
        !retained_final.is_empty(),
        "retained final transaction is empty"
    );

    fs::write(target.join("account-export.cbor"), &account_bytes)?;
    fs::write(target.join("request.cbor"), &request_bytes)?;
    fs::write(target.join("response.cbor"), &response_bytes)?;
    fs::write(target.join("review.json"), &review_bytes)?;

    if !multiple_recipient {
        currentize_ordinary_auxiliary_wires(
            &target,
            &mut manifest,
            &old_request,
            &request,
            old_review_hash,
            review_hash,
            old_account,
            account.account_commitment,
        )?;
    }

    let bindings = if multiple_recipient {
        manifest["bindings"]
            .as_object_mut()
            .context("multiple-recipient bindings")?
    } else {
        manifest.as_object_mut().context("ordinary manifest")?
    };
    bindings.insert(
        "account_commitment".to_owned(),
        json!(hex::encode(account.account_commitment.as_bytes())),
    );
    bindings.insert(
        "request_digest".to_owned(),
        json!(hex::encode(request.request_digest.as_bytes())),
    );
    bindings.insert(
        "review_hash".to_owned(),
        json!(hex::encode(review_hash.as_bytes())),
    );
    if !multiple_recipient {
        bindings.insert(
            "request_id".to_owned(),
            json!(hex::encode(request.request_id.as_bytes())),
        );
    }
    let artifacts = manifest["artifacts"]
        .as_object_mut()
        .context("retained artifact manifest")?;
    let artifact_names = artifacts.keys().cloned().collect::<Vec<_>>();
    for name in artifact_names {
        let bytes = fs::read(target.join(&name))
            .with_context(|| format!("read retained artifact {relative}/{name}"))?;
        artifacts.insert(name, descriptor_without_path(&bytes));
    }
    manifest["account_export_derivation"] =
        raw_seed_provenance("public raw 32-byte 0x53 seed, account 0");
    manifest["account_ur_type"] = json!(UrMessageType::Account.as_str());
    manifest["request_ur_type"] = json!(UrMessageType::SignRequest.as_str());
    manifest["response_ur_type"] = json!(UrMessageType::SignResponse.as_str());
    write_json(&target.join("manifest.json"), &manifest)?;

    for (name, expected) in immutable_source {
        let actual = Sha256::digest(fs::read(target.join(name))?);
        ensure!(
            actual == expected,
            "retained immutable artifact changed: {relative}/{name}"
        );
    }
    Ok(())
}

fn currentize_ordinary_auxiliary_wires(
    target: &Path,
    manifest: &mut Value,
    legacy_baseline: &LegacySigningRequest,
    current_baseline: &SigningRequest,
    legacy_review_hash: ReviewHash,
    current_review_hash: ReviewHash,
    legacy_account: AccountCommitment,
    current_account: AccountCommitment,
) -> Result<()> {
    let mut request_paths = Vec::new();
    let mut response_paths = Vec::new();
    collect_legacy_cbor_paths(target, target, &mut request_paths, &mut response_paths)?;

    for relative in &request_paths {
        if relative == Path::new("request.cbor") {
            continue;
        }
        let path = target.join(relative);
        let legacy = decode_legacy_signing_request(&fs::read(&path)?)
            .with_context(|| format!("decode retained request {}", relative.display()))?;
        let account = if legacy.account_commitment == legacy_account {
            current_account
        } else {
            legacy.account_commitment
        };
        let current = SigningRequest::new(
            legacy.request_id,
            legacy.network,
            account,
            legacy.pczt.clone(),
        )?;
        let mut bytes = Message::SigningRequest(current.clone()).encode()?;
        if relative == Path::new("negative/incorrect-request-digest.cbor") {
            let offset = bytes
                .windows(32)
                .rposition(|window| window == current.request_digest.as_bytes())
                .context("current request digest occurs in malformed request")?;
            bytes[offset] ^= 1;
        }
        fs::write(&path, bytes)?;
    }

    for relative in &response_paths {
        if relative == Path::new("response.cbor") {
            continue;
        }
        let path = target.join(relative);
        let legacy = decode_legacy_signing_response(&fs::read(&path)?)
            .with_context(|| format!("decode retained response {}", relative.display()))?;
        let current = current_signing_response(
            legacy,
            legacy_baseline,
            current_baseline,
            legacy_review_hash,
            current_review_hash,
            legacy_account,
            current_account,
        )?;
        fs::write(path, Message::SigningResponse(current).encode()?)?;
    }

    update_ordinary_vector_bindings(target, manifest, current_baseline)
}

fn collect_legacy_cbor_paths(
    root: &Path,
    directory: &Path,
    request_paths: &mut Vec<PathBuf>,
    response_paths: &mut Vec<PathBuf>,
) -> Result<()> {
    let mut entries = fs::read_dir(directory)?.collect::<std::io::Result<Vec<_>>>()?;
    entries.sort_by_key(|entry| entry.file_name());
    for entry in entries {
        let path = entry.path();
        if entry.file_type()?.is_dir() {
            collect_legacy_cbor_paths(root, &path, request_paths, response_paths)?;
        } else if path.extension().and_then(|value| value.to_str()) == Some("cbor") {
            let bytes = fs::read(&path)?;
            if bytes.first() != Some(&0x87) {
                continue;
            }
            let relative = path.strip_prefix(root)?.to_owned();
            match bytes.get(2) {
                Some(2) => request_paths.push(relative),
                Some(3) => response_paths.push(relative),
                _ => {}
            }
        }
    }
    Ok(())
}

fn update_ordinary_vector_bindings(
    target: &Path,
    manifest: &mut Value,
    baseline: &SigningRequest,
) -> Result<()> {
    for collection in ["positive_vectors", "negative_vectors"] {
        let Some(vectors) = manifest[collection].as_array_mut() else {
            continue;
        };
        for vector in vectors {
            if let Some(relative) = vector["request_artifact"].as_str() {
                let request = decode_current_signing_request(&fs::read(target.join(relative))?)?;
                vector["request_digest"] = json!(hex::encode(request.request_digest.as_bytes()));
            }
            if let Some(relative) = vector["source_request_artifact"].as_str() {
                let request = decode_current_signing_request(&fs::read(target.join(relative))?)?;
                vector["source_request_digest"] =
                    json!(hex::encode(request.request_digest.as_bytes()));
                vector["original_request_digest"] =
                    json!(hex::encode(baseline.request_digest.as_bytes()));
            }
            let name = vector["name"].as_str().context("ordinary vector name")?;
            let subdirectory = if collection == "positive_vectors" {
                "positive"
            } else {
                "negative"
            };
            let descriptor_path = target.join(subdirectory).join(format!("{name}.json"));
            if descriptor_path.is_file() {
                let mut descriptor = read_json(&descriptor_path)?;
                for field in [
                    "request_digest",
                    "source_request_digest",
                    "original_request_digest",
                ] {
                    if !vector[field].is_null() {
                        descriptor[field] = vector[field].clone();
                    }
                }
                write_json(&descriptor_path, &descriptor)?;
            }
        }
    }
    Ok(())
}

fn decode_current_signing_request(bytes: &[u8]) -> Result<SigningRequest> {
    let Message::SigningRequest(request) =
        Message::decode_for_ur_type(UrMessageType::SignRequest.as_str(), bytes)?
    else {
        bail!("expected current signing request")
    };
    Ok(request)
}

fn current_signing_response(
    legacy: LegacySigningResponse,
    legacy_baseline: &LegacySigningRequest,
    current_baseline: &SigningRequest,
    legacy_review_hash: ReviewHash,
    current_review_hash: ReviewHash,
    legacy_account: AccountCommitment,
    current_account: AccountCommitment,
) -> Result<SigningResponse> {
    SigningResponse::new(
        legacy.request_id,
        if legacy.account_commitment == legacy_account {
            current_account
        } else {
            legacy.account_commitment
        },
        if legacy.request_digest == legacy_baseline.request_digest {
            current_baseline.request_digest
        } else {
            legacy.request_digest
        },
        if legacy.review_hash == legacy_review_hash {
            current_review_hash
        } else {
            legacy.review_hash
        },
        legacy.signatures,
    )
    .map_err(Into::into)
}

fn currentize_native_immediate(source_root: &Path, destination: &Path) -> Result<()> {
    let source = source_root.join(NATIVE_IMMEDIATE);
    let target = destination.join(NATIVE_IMMEDIATE);
    copy_tree(&source, &target)?;
    let mut cases = read_json(&target.join("cases.json"))?;
    for case in cases["cases"]
        .as_array_mut()
        .context("native Immediate cases")?
    {
        let label = case["case"].as_str().context("native Immediate case")?;
        let network = if label.starts_with("main-") {
            NetworkId::Mainnet
        } else if label.starts_with("test-") {
            NetworkId::Testnet
        } else {
            bail!("unknown native Immediate network: {label}")
        };
        let (account, _) = bip39_account(network)?;
        let directory = target.join(label);
        let request_path = directory.join("request.cbor");
        let response_path = directory.join("response.cbor");
        let legacy_request = decode_legacy_signing_request(&fs::read(&request_path)?)?;
        let request = current_request_from_legacy(&legacy_request, account.account_commitment)?;
        let request_bytes = Message::SigningRequest(request.clone()).encode()?;
        let legacy_response = decode_legacy_signing_response(&fs::read(&response_path)?)?;
        let response = current_response_from_legacy(&legacy_response, &legacy_request, &request)?;
        let response_bytes = Message::SigningResponse(response).encode()?;
        fs::write(&request_path, &request_bytes)?;
        fs::write(&response_path, &response_bytes)?;
        for file in case["files"]
            .as_array_mut()
            .context("native Immediate case files")?
        {
            let relative = file["path"]
                .as_str()
                .context("native Immediate case file path")?;
            if relative == "request.cbor" {
                *file = descriptor(relative, &request_bytes);
            } else if relative == "response.cbor" {
                *file = descriptor(relative, &response_bytes);
            }
        }
    }
    write_json(&target.join("cases.json"), &cases)?;

    let mut index = read_json(&target.join("INDEX.json"))?;
    for file in index["files"]
        .as_array_mut()
        .context("native Immediate index files")?
    {
        let relative = file["path"]
            .as_str()
            .context("native Immediate index path")?
            .to_owned();
        let bytes = fs::read(target.join(&relative))?;
        *file = descriptor(&relative, &bytes);
    }
    write_json(&target.join("INDEX.json"), &index)
}

fn currentize_native_corpus(source_root: &Path, destination: &Path) -> Result<()> {
    let source = source_root.join(NATIVE_CORPUS);
    let target = destination.join(NATIVE_CORPUS);
    copy_tree(&source, &target)?;
    let mut index = read_json(&target.join("INDEX.json"))?;
    let fixtures = index["fixtures"]
        .as_array_mut()
        .context("native corpus fixtures")?;
    for fixture in fixtures {
        let label = fixture["fixture"].as_str().context("native fixture")?;
        let network = parse_network(fixture["network"].as_str().context("native network")?)?;
        let (account_export, account) = bip39_account(network)?;
        let directory = target.join(label);
        remove_if_present(&directory.join("account-pairing.cbor"))?;
        fs::write(directory.join("account-export.cbor"), &account)?;
        let mut manifest = read_json(&directory.join("manifest.json"))?;
        let request_path = directory.join("request.cbor");
        let response_path = directory.join("response.cbor");
        let legacy_request = decode_legacy_signing_request(&fs::read(&request_path)?)?;
        let request =
            current_request_from_legacy(&legacy_request, account_export.account_commitment)?;
        let request_bytes = Message::SigningRequest(request.clone()).encode()?;
        let legacy_response = decode_legacy_signing_response(&fs::read(&response_path)?)?;
        let response = current_response_from_legacy(&legacy_response, &legacy_request, &request)?;
        let response_bytes = Message::SigningResponse(response).encode()?;
        fs::write(&request_path, &request_bytes)?;
        fs::write(&response_path, &response_bytes)?;
        manifest["files"]["account"] = descriptor("account-export.cbor", &account);
        manifest["files"]["request"] = descriptor("request.cbor", &request_bytes);
        manifest["files"]["response"] = descriptor("response.cbor", &response_bytes);
        let manifest_object = manifest.as_object_mut().context("native manifest object")?;
        manifest_object.remove("pairing_derivation");
        manifest_object.remove("request_kind");
        manifest["account_export_derivation"] = bip39_provenance();
        manifest["account_ur_type"] = json!(UrMessageType::Account.as_str());
        manifest["request_ur_type"] = json!(UrMessageType::SignRequest.as_str());
        manifest["response_ur_type"] = json!(UrMessageType::SignResponse.as_str());
        let manifest_bytes = pretty(&manifest)?;
        fs::write(directory.join("manifest.json"), &manifest_bytes)?;
        fixture["manifest"] = descriptor("manifest.json", &manifest_bytes);
    }
    index
        .as_object_mut()
        .context("native index object")?
        .remove("pairing_derivation");
    index["account_export_derivation"] = bip39_provenance();
    write_json(&target.join("INDEX.json"), &index)
}

fn currentize_approved_schedule(source_root: &Path, destination: &Path) -> Result<()> {
    let source = source_root.join(APPROVED_SCHEDULE);
    let target = destination.join(APPROVED_SCHEDULE);
    copy_tree(&source, &target)?;
    let mut index = read_json(&target.join("INDEX.json"))?;
    let fixtures = index["fixtures"]
        .as_array_mut()
        .context("approved schedule fixtures")?;
    let (account, account_bytes) = raw_seed_account(NetworkId::Testnet, &[0; 32])?;
    for fixture in fixtures {
        let label = fixture["fixture"].as_str().context("approved fixture")?;
        let directory = target.join(label);
        remove_if_present(&directory.join("account-pairing.cbor"))?;
        fs::write(directory.join("account-export.cbor"), &account_bytes)?;
        let mut manifest = read_json(&directory.join("manifest.json"))?;
        ensure!(
            manifest["public_seed_hex"] == "00".repeat(32),
            "approved schedule seed authority differs"
        );
        let object = manifest
            .as_object_mut()
            .context("schedule manifest object")?;
        object.remove("account_pairing");
        object.remove("pairing_derivation");
        manifest["account_export"] = descriptor("account-export.cbor", &account_bytes);
        manifest["account_export_derivation"] = raw_seed_provenance("public raw 32-byte zero seed");
        manifest["account_ur_type"] = json!(UrMessageType::Account.as_str());
        manifest["request_ur_type"] = json!(UrMessageType::SignRequest.as_str());
        let nodes = manifest["nodes"]
            .as_array_mut()
            .context("approved schedule nodes")?;
        for node in nodes {
            let request_descriptor = node["single_request"]
                .as_object_mut()
                .context("approved schedule request descriptor")?;
            let relative = request_descriptor["path"]
                .as_str()
                .context("approved schedule request path")?
                .to_owned();
            let path = directory.join(&relative);
            let legacy_request = decode_legacy_signing_request(&fs::read(&path)?)?;
            let request = current_request_from_legacy(&legacy_request, account.account_commitment)?;
            let bytes = Message::SigningRequest(request).encode()?;
            fs::write(&path, &bytes)?;
            *request_descriptor = descriptor(&relative, &bytes)
                .as_object()
                .context("request descriptor object")?
                .clone();
        }
        let manifest_bytes = pretty(&manifest)?;
        fs::write(directory.join("manifest.json"), &manifest_bytes)?;
        fixture["manifest"] = descriptor("manifest.json", &manifest_bytes);
    }
    index
        .as_object_mut()
        .context("schedule index object")?
        .remove("pairing_derivation");
    index["account_export_derivation"] = raw_seed_provenance("public raw 32-byte zero seed");
    write_json(&target.join("INDEX.json"), &index)
}

fn currentize_governance_bip39(source_root: &Path, destination: &Path) -> Result<()> {
    let source = source_root.join(GOVERNANCE_BIP39);
    let target = destination.join(GOVERNANCE_BIP39);
    copy_tree(&source, &target)?;
    let mut index = read_json(&target.join("SOURCE_INDEX.json"))?;
    let scenarios = index["scenarios"]
        .as_array_mut()
        .context("governance BIP39 scenarios")?;
    let mut file_updates = Vec::new();
    for scenario in scenarios {
        let label = scenario["scenario"]
            .as_str()
            .context("governance scenario")?;
        let network = parse_network(scenario["network"].as_str().context("governance network")?)?;
        let (_, account) = bip39_account(network)?;
        let directory = target.join(label);
        remove_if_present(&directory.join("pairing.cbor"))?;
        fs::write(directory.join("account-export.cbor"), &account)?;
        let mut manifest = read_json(&directory.join("manifest.json"))?;
        ensure!(
            manifest["public_synthetic_seed_hex"]
                == "408b285c123836004f4b8842c89324c1f01382450c0d439af345ba7fc49acf705489c6fc77dbd4e3dc1dd8cc6bc9f043db8ada1e243c4a0eafb290d399480840",
            "governance BIP39 seed authority differs"
        );
        let object = manifest
            .as_object_mut()
            .context("governance manifest object")?;
        object.remove("pairing");
        object.remove("pairing_derivation");
        manifest["account_export"] = descriptor("account-export.cbor", &account);
        manifest["account_export_derivation"] = bip39_provenance();
        manifest["account_ur_type"] = json!(UrMessageType::Account.as_str());
        let manifest_bytes = pretty(&manifest)?;
        fs::write(directory.join("manifest.json"), &manifest_bytes)?;

        let account_path = format!("{label}/account-export.cbor");
        let manifest_path = format!("{label}/manifest.json");
        scenario
            .as_object_mut()
            .context("governance scenario object")?
            .remove("pairing");
        scenario["account_export"] = descriptor_without_path(&account);
        scenario["manifest"] = descriptor_without_path(&manifest_bytes);
        file_updates.push((account_path, descriptor_without_path(&account)));
        file_updates.push((manifest_path, descriptor_without_path(&manifest_bytes)));
    }
    let files = index["files"]
        .as_object_mut()
        .context("governance BIP39 files")?;
    for (path, descriptor) in file_updates {
        files.insert(path, descriptor);
    }
    let index_object = index.as_object_mut().context("governance index object")?;
    index_object.remove("pairing_derivation");
    if let Some(files) = index_object.get_mut("files").and_then(Value::as_object_mut) {
        files.retain(|path, _| !path.ends_with("/pairing.cbor"));
    }
    index["account_export_derivation"] = bip39_provenance();
    write_json(&target.join("SOURCE_INDEX.json"), &index)
}

fn currentize_governance_raw(source_root: &Path, destination: &Path) -> Result<()> {
    let source = source_root.join(GOVERNANCE_RAW);
    let target = destination.join(GOVERNANCE_RAW);
    copy_tree(&source, &target)?;
    let mut manifests = fs::read_dir(&target)?.collect::<std::io::Result<Vec<_>>>()?;
    manifests.sort_by_key(|entry| entry.file_name());
    for entry in manifests {
        let path = entry.path();
        if path.extension().and_then(|value| value.to_str()) != Some("json") {
            continue;
        }
        let manifest = read_json(&path)?;
        let network = parse_network(manifest["network"].as_str().context("raw network")?)?;
        let seed = hex::decode(
            manifest["public_synthetic_seed_hex"]
                .as_str()
                .context("raw seed")?,
        )?;
        ensure!(
            seed == vec![0x42; 64],
            "governance raw seed authority differs"
        );
        let (account, account_bytes) = raw_seed_account(network, &seed)?;
        ensure!(
            account.canonical_ufvk == manifest["canonical_ufvk"].as_str().context("raw UFVK")?,
            "governance raw UFVK differs"
        );
        let stem = path.file_stem().context("raw manifest stem")?;
        remove_if_present(&target.join(stem).with_extension("pairing.cbor"))?;
        fs::write(
            target
                .join(format!("{}-account-export", stem.to_string_lossy()))
                .with_extension("cbor"),
            account_bytes,
        )?;
    }
    Ok(())
}

fn bip39_account(network: NetworkId) -> Result<(AccountExport, Vec<u8>)> {
    let mut words = [0_u16; 24];
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(&words, network)
        .map_err(|_| anyhow::anyhow!("restore public BIP39 fixture"))?;
    let answers = draft
        .confirmation_positions()
        .iter()
        .map(|position| words[*position as usize])
        .collect::<Vec<_>>();
    let material: VaultMaterial = draft
        .confirm(&answers)
        .map_err(|_| anyhow::anyhow!("confirm public BIP39 fixture"))?;
    let account = material
        .account_export()
        .map_err(|_| anyhow::anyhow!("derive public BIP39 account"))?;
    let bytes = Message::AccountExport(account.clone()).encode()?;
    Ok((account, bytes))
}

#[derive(Debug)]
struct LegacyAccountExport {
    network: NetworkId,
    account_index: u32,
    seed_fingerprint: SeedFingerprint,
    canonical_ufvk: String,
    account_commitment: AccountCommitment,
}

#[derive(Debug)]
struct LegacySigningRequest {
    request_id: RequestId,
    network: NetworkId,
    account_commitment: AccountCommitment,
    pczt: Vec<u8>,
    request_digest: vault_protocol::RequestDigest,
}

#[derive(Debug)]
struct LegacySigningResponse {
    request_id: RequestId,
    account_commitment: AccountCommitment,
    request_digest: vault_protocol::RequestDigest,
    review_hash: ReviewHash,
    signatures: Vec<ActionSignature>,
}

fn current_request_from_legacy(
    legacy: &LegacySigningRequest,
    expected_account: AccountCommitment,
) -> Result<SigningRequest> {
    ensure!(
        legacy.account_commitment == expected_account,
        "legacy request account differs"
    );
    SigningRequest::new(
        legacy.request_id,
        legacy.network,
        expected_account,
        legacy.pczt.clone(),
    )
    .map_err(Into::into)
}

fn current_response_from_legacy(
    legacy: &LegacySigningResponse,
    legacy_request: &LegacySigningRequest,
    current_request: &SigningRequest,
) -> Result<SigningResponse> {
    ensure!(
        legacy.request_id == legacy_request.request_id,
        "legacy response request differs"
    );
    ensure!(
        legacy.account_commitment == legacy_request.account_commitment,
        "legacy response account differs"
    );
    ensure!(
        legacy.request_digest == legacy_request.request_digest,
        "legacy response digest differs"
    );
    SigningResponse::new(
        current_request.request_id,
        current_request.account_commitment,
        current_request.request_digest,
        legacy.review_hash,
        legacy.signatures.clone(),
    )
    .map_err(Into::into)
}

fn decode_legacy_account_export(bytes: &[u8]) -> Result<LegacyAccountExport> {
    let mut decoder = LegacyDecoder::new(bytes);
    ensure!(decoder.array()? == 7, "legacy account export shape");
    ensure!(decoder.u8()? == 1, "legacy account export version");
    ensure!(decoder.u8()? == 1, "legacy account export kind");
    let network = NetworkId::try_from(decoder.u8()?)?;
    let account_index = decoder.u32()?;
    let seed_fingerprint = SeedFingerprint::new(read_fixed::<32>(&mut decoder)?);
    let canonical_ufvk = decoder.text()?.to_owned();
    let account_commitment = AccountCommitment::new(read_fixed::<32>(&mut decoder)?);
    ensure!(
        decoder.position() == bytes.len(),
        "legacy account export trailing bytes"
    );
    Ok(LegacyAccountExport {
        network,
        account_index,
        seed_fingerprint,
        canonical_ufvk,
        account_commitment,
    })
}

fn verify_legacy_single_account(
    label: &str,
    bytes: &[u8],
    manifest_commitment: AccountCommitment,
    seed: &[u8],
    current: &AccountExport,
) -> Result<()> {
    let legacy = decode_legacy_account_export(bytes)?;
    ensure!(
        legacy.network == current.network,
        "{label}: account network changed"
    );
    ensure!(legacy.account_index == 0, "{label}: account index changed");
    ensure!(
        legacy.seed_fingerprint == current.seed_fingerprint,
        "{label}: seed fingerprint changed"
    );
    ensure!(
        legacy.account_commitment == manifest_commitment,
        "{label}: manifest account commitment differs"
    );

    let params = Network::TestNetwork;
    let usk = UnifiedSpendingKey::from_seed(&params, seed, AccountId::ZERO)
        .map_err(|error| anyhow::anyhow!("{label}: derive source account: {error:?}"))?;
    let expected_full = usk.to_unified_full_viewing_key();
    ensure!(
        legacy.canonical_ufvk == expected_full.encode(&params),
        "{label}: retained O+S+T UFVK is not derived from the declared seed"
    );
    let projected = UnifiedFullViewingKey::decode(&params, &current.canonical_ufvk)
        .map_err(|error| anyhow::anyhow!("{label}: decode current O+T UFVK: {error}"))?;
    ensure!(
        expected_full
            .orchard()
            .context("source account has no Orchard component")?
            .to_bytes()
            == projected
                .orchard()
                .context("current account has no Orchard component")?
                .to_bytes(),
        "{label}: Orchard component changed"
    );
    ensure!(
        expected_full
            .transparent()
            .context("source account has no transparent component")?
            .serialize()
            == projected
                .transparent()
                .context("current account has no transparent component")?
                .serialize(),
        "{label}: transparent account key changed"
    );
    Ok(())
}

fn decode_legacy_signing_request(bytes: &[u8]) -> Result<LegacySigningRequest> {
    let mut decoder = LegacyDecoder::new(bytes);
    ensure!(decoder.array()? == 7, "legacy signing request shape");
    ensure!(decoder.u8()? == 1, "legacy signing request version");
    ensure!(decoder.u8()? == 2, "legacy signing request kind");
    let request_id = RequestId(read_fixed::<32>(&mut decoder)?);
    let network = NetworkId::try_from(decoder.u8()?)?;
    let account_commitment = AccountCommitment::new(read_fixed::<32>(&mut decoder)?);
    let pczt = decoder.bytes()?.to_vec();
    let request_digest = vault_protocol::RequestDigest::new(read_fixed::<32>(&mut decoder)?);
    ensure!(
        decoder.position() == bytes.len(),
        "legacy request trailing bytes"
    );
    Ok(LegacySigningRequest {
        request_id,
        network,
        account_commitment,
        pczt,
        request_digest,
    })
}

fn decode_legacy_signing_response(bytes: &[u8]) -> Result<LegacySigningResponse> {
    let mut decoder = LegacyDecoder::new(bytes);
    ensure!(decoder.array()? == 7, "legacy signing response shape");
    ensure!(decoder.u8()? == 1, "legacy signing response version");
    ensure!(decoder.u8()? == 3, "legacy signing response kind");
    let request_id = RequestId(read_fixed::<32>(&mut decoder)?);
    let account_commitment = AccountCommitment::new(read_fixed::<32>(&mut decoder)?);
    let request_digest = vault_protocol::RequestDigest::new(read_fixed::<32>(&mut decoder)?);
    let review_hash = ReviewHash::new(read_fixed::<32>(&mut decoder)?);
    let count = decoder.array()?;
    let mut signatures = Vec::with_capacity(count);
    for _ in 0..count {
        ensure!(decoder.array()? == 3, "legacy signature shape");
        signatures.push(ActionSignature {
            pool: PoolId::try_from(decoder.u8()?)?,
            action_index: decoder.u32()?,
            signature: read_fixed::<64>(&mut decoder)?,
        });
    }
    ensure!(
        decoder.position() == bytes.len(),
        "legacy response trailing bytes"
    );
    Ok(LegacySigningResponse {
        request_id,
        account_commitment,
        request_digest,
        review_hash,
        signatures,
    })
}

fn read_fixed<const N: usize>(decoder: &mut LegacyDecoder<'_>) -> Result<[u8; N]> {
    decoder
        .bytes()?
        .try_into()
        .map_err(|_| anyhow::anyhow!("expected {N} bytes"))
}

/// Minimal reader for the two unreleased fixed-array envelopes accepted only
/// by this host transition. It is deliberately not a protocol decoder.
struct LegacyDecoder<'a> {
    bytes: &'a [u8],
    position: usize,
}

impl<'a> LegacyDecoder<'a> {
    fn new(bytes: &'a [u8]) -> Self {
        Self { bytes, position: 0 }
    }

    fn position(&self) -> usize {
        self.position
    }

    fn array(&mut self) -> Result<usize> {
        let (major, value) = self.head()?;
        ensure!(major == 4, "legacy value is not an array");
        usize::try_from(value).context("legacy array length")
    }

    fn u8(&mut self) -> Result<u8> {
        let value = self.unsigned()?;
        u8::try_from(value).context("legacy u8")
    }

    fn u32(&mut self) -> Result<u32> {
        let value = self.unsigned()?;
        u32::try_from(value).context("legacy u32")
    }

    fn bytes(&mut self) -> Result<&'a [u8]> {
        let (major, value) = self.head()?;
        ensure!(major == 2, "legacy value is not bytes");
        let length = usize::try_from(value).context("legacy byte length")?;
        let end = self
            .position
            .checked_add(length)
            .context("legacy byte range overflow")?;
        let value = self
            .bytes
            .get(self.position..end)
            .context("truncated legacy bytes")?;
        self.position = end;
        Ok(value)
    }

    fn text(&mut self) -> Result<&'a str> {
        let (major, value) = self.head()?;
        ensure!(major == 3, "legacy value is not text");
        let length = usize::try_from(value).context("legacy text length")?;
        let end = self
            .position
            .checked_add(length)
            .context("legacy text range overflow")?;
        let value = self
            .bytes
            .get(self.position..end)
            .context("truncated legacy text")?;
        self.position = end;
        std::str::from_utf8(value).context("legacy text is not UTF-8")
    }

    fn unsigned(&mut self) -> Result<u64> {
        let (major, value) = self.head()?;
        ensure!(major == 0, "legacy value is not unsigned");
        Ok(value)
    }

    fn head(&mut self) -> Result<(u8, u64)> {
        let first = *self
            .bytes
            .get(self.position)
            .context("truncated legacy value")?;
        self.position += 1;
        let major = first >> 5;
        let additional = first & 0x1f;
        let value = match additional {
            value @ 0..=23 => u64::from(value),
            24 => u64::from(self.take_array::<1>()?[0]),
            25 => u64::from(u16::from_be_bytes(self.take_array()?)),
            26 => u64::from(u32::from_be_bytes(self.take_array()?)),
            27 => u64::from_be_bytes(self.take_array()?),
            _ => bail!("indefinite or reserved legacy CBOR item"),
        };
        Ok((major, value))
    }

    fn take_array<const N: usize>(&mut self) -> Result<[u8; N]> {
        let end = self
            .position
            .checked_add(N)
            .context("legacy scalar range overflow")?;
        let value = self
            .bytes
            .get(self.position..end)
            .context("truncated legacy scalar")?
            .try_into()
            .expect("slice length checked");
        self.position = end;
        Ok(value)
    }
}

fn raw_seed_account(network: NetworkId, seed: &[u8]) -> Result<(AccountExport, Vec<u8>)> {
    let params = match network {
        NetworkId::Mainnet => Network::MainNetwork,
        NetworkId::Testnet => Network::TestNetwork,
    };
    let usk = UnifiedSpendingKey::from_seed(&params, seed, AccountId::ZERO)
        .map_err(|error| anyhow::anyhow!("derive raw-seed account: {error:?}"))?;
    let full = usk.to_unified_full_viewing_key();
    let orchard = full.orchard().context("raw-seed Orchard key")?;
    let transparent: [u8; 65] = full
        .transparent()
        .context("raw-seed transparent key")?
        .serialize()
        .try_into()
        .map_err(|_| anyhow::anyhow!("raw-seed transparent key length"))?;
    let ufvk = Ufvk::try_from_items(vec![
        Fvk::Orchard(orchard.to_bytes()),
        Fvk::P2pkh(transparent),
    ])?
    .encode(&params.network_type());
    let fingerprint =
        zip32::fingerprint::SeedFingerprint::from_seed(seed).context("raw-seed fingerprint")?;
    let account = AccountExport::new(
        network,
        0,
        SeedFingerprint::new(fingerprint.to_bytes()),
        ufvk,
    )?;
    let bytes = Message::AccountExport(account.clone()).encode()?;
    Ok((account, bytes))
}

fn parse_network(value: &str) -> Result<NetworkId> {
    match value {
        "mainnet" => Ok(NetworkId::Mainnet),
        "testnet" => Ok(NetworkId::Testnet),
        _ => bail!("unsupported network {value}"),
    }
}

fn bip39_provenance() -> Value {
    json!({
        "authority": "public BIP39 256-bit entropy-zero vector, empty passphrase, account 0",
        "producer_artifacts": "retained from the original producer source",
        "account_export": "derived by the current VaultMaterial semantic account export"
    })
}

fn raw_seed_provenance(authority: &str) -> Value {
    json!({
        "authority": authority,
        "producer_artifacts": "retained from the original producer source",
        "account_export": "derived by the current Vault canonical Orchard-plus-P2PKH account export"
    })
}

fn descriptor(path: &str, bytes: &[u8]) -> Value {
    json!({"path": path, "bytes": bytes.len(), "sha256": hex::encode(Sha256::digest(bytes))})
}

fn descriptor_without_path(bytes: &[u8]) -> Value {
    json!({"bytes": bytes.len(), "sha256": hex::encode(Sha256::digest(bytes))})
}

fn read_json(path: &Path) -> Result<Value> {
    serde_json::from_slice(&fs::read(path)?).with_context(|| format!("parse {}", path.display()))
}

fn pretty(value: &Value) -> Result<Vec<u8>> {
    Ok(serde_json::to_vec_pretty(value)?)
}

fn write_json(path: &Path, value: &Value) -> Result<()> {
    fs::write(path, pretty(value)?)?;
    Ok(())
}

fn remove_if_present(path: &Path) -> Result<()> {
    match fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(error).with_context(|| format!("remove {}", path.display())),
    }
}

fn copy_tree(source: &Path, destination: &Path) -> Result<()> {
    ensure!(
        !destination.exists(),
        "destination exists: {}",
        destination.display()
    );
    fs::create_dir_all(destination)?;
    let mut entries = fs::read_dir(source)?.collect::<std::io::Result<Vec<_>>>()?;
    entries.sort_by_key(|entry| entry.file_name());
    for entry in entries {
        let source_path = entry.path();
        let target_path = destination.join(entry.file_name());
        let kind = entry.file_type()?;
        if kind.is_dir() {
            copy_tree(&source_path, &target_path)?;
        } else if kind.is_file() {
            fs::copy(&source_path, &target_path)?;
        } else {
            bail!("unsupported fixture entry: {}", source_path.display());
        }
    }
    Ok(())
}
