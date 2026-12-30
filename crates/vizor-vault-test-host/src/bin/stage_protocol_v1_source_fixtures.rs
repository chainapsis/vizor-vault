//! Stages and validates the current public account and signing-round inputs.
use anyhow::{Context, Result, bail, ensure};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    fs,
    path::{Path, PathBuf},
};
use vizor_vault_core::{signing_account::SigningAccountContext, spend::SpendPolicy};
use vizor_vault_protocol::{
    AccountExport, Message, MessageKind, NetworkId, signing_round::SigningRoundRequest,
};
use vizor_vault_store::{native_vault::VaultDraft, native_vault::VaultMaterial};
const GOVERNANCE_BIP39: &str = "fixtures/governance-bip39-v1";
const GOVERNANCE_RAW: &str = "fixtures/governance-v3";
fn main() -> Result<()> {
    let mut args = std::env::args_os().skip(1);
    let source = PathBuf::from(args.next().context("source root")?);
    let target = PathBuf::from(args.next().context("fresh destination")?);
    ensure!(args.next().is_none(), "two arguments required");
    ensure!(!target.exists(), "fresh destination required");
    fs::create_dir(&target)?;
    for family in [
        "fixtures/native-producer-roundtrip",
        "fixtures/native-immediate-producer",
        "fixtures/approved-schedule-producer",
    ] {
        copy_tree(&source.join(family), &target.join(family))?;
    }
    // This producer reads the embedded public originals, never a partially written stage.
    ensure!(std::env::var_os("VAULT_PROTOCOL_V1_STAGED_ROOT").is_none());
    let producer = target.join("fixtures/native-producer-roundtrip");
    for case in vizor_vault_test_host::native_producer_corpus::NativeCorpusCase::ALL {
        vizor_vault_test_host::native_producer_corpus::validate_case(case)?;
        let directory = producer.join(case.label());
        let path = directory.join("manifest.json");
        ensure!(fs::read(&path)? == case.source_manifest());
        let mut manifest = read_json(&path)?;
        for (key, bytes) in [
            ("request", case.request_bytes()),
            ("response", case.response_bytes()),
        ] {
            let name = format!("{key}.pb");
            let file = directory.join(&name);
            ensure!(manifest["files"][key] == descriptor(&name, &fs::read(&file)?));
            fs::write(file, bytes)?;
            manifest["files"][key] = descriptor(&name, bytes);
        }
        write_json(&path, &manifest)?;
    }
    update_manifest_index(&producer)?;
    let immediate = target.join("fixtures/native-immediate-producer");
    let mut index = read_json(&immediate.join("INDEX.json"))?;
    let files = index["files"].as_array_mut().context("Immediate index")?;
    for case in vizor_vault_test_host::native_immediate_corpus::NativeImmediateCase::ALL {
        vizor_vault_test_host::native_immediate_corpus::verify_case_response(
            case,
            case.response_bytes(),
        )?;
        for (key, bytes) in [
            ("request", case.request_bytes()),
            ("response", case.response_bytes()),
        ] {
            let name = format!("{}/{key}.pb", case.label());
            let file = immediate.join(&name);
            let entry = files
                .iter_mut()
                .find(|entry| entry["path"] == name)
                .context("Immediate file")?;
            ensure!(*entry == descriptor(&name, &fs::read(&file)?));
            fs::write(file, bytes)?;
            *entry = descriptor(&name, bytes);
        }
    }
    write_json(&immediate.join("INDEX.json"), &index)?;
    let approved = target.join("fixtures/approved-schedule-producer");
    for entry in fs::read_dir(&approved)? {
        let directory = entry?.path();
        if !directory.is_dir() {
            continue;
        }
        let Message::AccountExport(account) = Message::decode_for_kind(
            MessageKind::Account,
            &fs::read(directory.join("account-export.pb"))?,
        )?
        else {
            bail!("account required")
        };
        ensure!(
            account
                == vizor_vault_test_host::round_fixture::account_from_seed(
                    NetworkId::Testnet,
                    &[0; 32]
                )?,
            "fresh public account differs"
        );
        let context = SigningAccountContext::from_account_export(&account)?;
        let mut manifest = read_json(&directory.join("manifest.json"))?;
        for node in manifest["nodes"].as_array_mut().context("nodes")? {
            let relative = node["single_request"]["path"]
                .as_str()
                .context("node request")?
                .to_owned();
            let file = directory.join(&relative).canonicalize()?;
            ensure!(file.starts_with(directory.canonicalize()?));
            let source = fs::read(&file)?;
            ensure!(node["single_request"] == descriptor(&relative, &source));
            let bytes =
                vizor_vault_test_host::round_fixture::retained_public_request(&source).encode()?;
            let request = SigningRoundRequest::decode(&bytes)?;
            fs::write(file, &bytes)?;
            node["single_request"] = descriptor(&relative, &bytes);
            ensure!(
                request.account_commitment() == account.account_commitment,
                "node account differs"
            );
            context.validate_member(
                SpendPolicy::provisional(account.network),
                request.children()[0].request(),
                vizor_vault_core::spend::SpendScope::Single,
            )?;
        }
        write_json(&directory.join("manifest.json"), &manifest)?;
    }
    update_manifest_index(&approved)?;
    currentize_governance_bip39(&source, &target)?;
    currentize_governance_raw(&source, &target)?;
    Ok(())
}

fn update_manifest_index(root: &Path) -> Result<()> {
    let path = root.join("INDEX.json");
    let mut index = read_json(&path)?;
    for row in index["fixtures"].as_array_mut().context("fixture index")? {
        let label = row["fixture"].as_str().context("fixture label")?;
        ensure!(
            label
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'-')
        );
        let bytes = fs::read(root.join(label).join("manifest.json"))?;
        row["manifest"] = descriptor("manifest.json", &bytes);
    }
    write_json(&path, &index)
}

fn raw_seed_account(network: NetworkId, seed: &[u8]) -> Result<(AccountExport, Vec<u8>)> {
    let account = vizor_vault_test_host::round_fixture::account_from_seed(network, seed)?;
    let bytes = Message::AccountExport(account.clone()).encode()?;
    Ok((account, bytes))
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
        let (export, account) = bip39_account(network)?;
        let directory = target.join(label);
        remove_if_present(&directory.join("pairing.pb"))?;
        fs::write(directory.join("account-export.pb"), &account)?;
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
        object.remove("account_ur_type");
        manifest["canonical_ufvk"] = json!(export.canonical_ufvk);
        manifest["account_commitment_hex"] =
            json!(hex::encode(export.account_commitment.as_bytes()));
        manifest["account_export"] = descriptor("account-export.pb", &account);
        manifest["account_export_derivation"] = bip39_provenance();
        manifest["account_kind"] = json!(MessageKind::Account as u8);
        if let Some(bundles) = manifest["bundles"].as_array_mut() {
            for bundle in bundles {
                if let Some(object) = bundle.as_object_mut() {
                    object.remove("keystone_pczt");
                    object.remove("keystone_redacted_pczt");
                }
            }
        }
        for entry in fs::read_dir(&directory)? {
            let path = entry?.path();
            if path
                .file_name()
                .and_then(|s| s.to_str())
                .is_some_and(|s| s.ends_with("-keystone.pczt"))
            {
                fs::remove_file(path)?;
            }
        }
        let manifest_bytes = pretty_line(&manifest)?;
        fs::write(directory.join("manifest.json"), &manifest_bytes)?;

        let account_path = format!("{label}/account-export.pb");
        let manifest_path = format!("{label}/manifest.json");
        scenario
            .as_object_mut()
            .context("governance scenario object")?
            .remove("pairing");
        scenario["canonical_ufvk"] = json!(export.canonical_ufvk);
        scenario["account_commitment_hex"] =
            json!(hex::encode(export.account_commitment.as_bytes()));
        if let Some(bundles) = scenario["bundles"].as_array_mut() {
            for bundle in bundles {
                if let Some(o) = bundle.as_object_mut() {
                    o.remove("keystone_redacted_pczt");
                }
            }
        }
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
        files.retain(|path, _| !path.ends_with("/pairing.pb") && !path.ends_with("-keystone.pczt"));
    }
    index["account_export_derivation"] = bip39_provenance();
    index["file_count"] = json!(40);
    index["indexed_artifact_count"] = json!(32);
    index.as_object_mut().unwrap().remove("root");
    index.as_object_mut().unwrap().remove("source_sha");
    fs::write(target.join("SOURCE_INDEX.json"), pretty_line(&index)?)?;
    Ok(())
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
        let mut manifest = manifest;
        manifest["canonical_ufvk"] = json!(account.canonical_ufvk);
        write_json(&path, &manifest)?;
        let stem = path.file_stem().context("raw manifest stem")?;
        remove_if_present(&target.join(stem).with_extension("pairing.pb"))?;
        fs::write(
            target
                .join(format!("{}-account-export", stem.to_string_lossy()))
                .with_extension("pb"),
            account_bytes,
        )?;
    }
    Ok(())
}

fn bip39_account(network: NetworkId) -> Result<(AccountExport, zeroize::Zeroizing<Vec<u8>>)> {
    let mut words = [0_u16; 24];
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(&words, network)
        .map_err(|_| anyhow::anyhow!("restore public BIP39 fixture"))?;

    let material: VaultMaterial = draft
        .complete_restore()
        .map_err(|_| anyhow::anyhow!("confirm public BIP39 fixture"))?;
    let account = material
        .account_export()
        .map_err(|_| anyhow::anyhow!("derive public BIP39 account"))?;
    let bytes = Message::AccountExport(account.clone()).encode_zeroizing()?;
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

fn pretty_line(value: &Value) -> Result<Vec<u8>> {
    let mut bytes = pretty(value)?;
    bytes.push(b'\n');
    Ok(bytes)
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
