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
use vault_protocol::{
    AccountCommitment, AccountExport, ActionSignature, Message, NetworkId, PoolId, RequestId,
    ReviewHash, SeedFingerprint, SigningRequest, SigningResponse, UrMessageType,
};
use zcash_address::unified::{Encoding, Fvk, Ufvk};
use zcash_keys::keys::UnifiedSpendingKey;
use zcash_protocol::consensus::{Network, Parameters};
use zip32::AccountId;

const NATIVE_CORPUS: &str = "fixtures/native-producer-roundtrip";
const APPROVED_SCHEDULE: &str = "fixtures/approved-schedule-producer";
const GOVERNANCE_BIP39: &str = "crates/vault-core/tests/fixtures/governance-bip39-v1";
const GOVERNANCE_RAW: &str = "crates/vault-core/tests/fixtures/governance-v3";
const NATIVE_IMMEDIATE: &str = "fixtures/native-immediate-producer";

fn main() -> Result<()> {
    let mut args = std::env::args_os().skip(1);
    let source_root = args
        .next()
        .map(PathBuf::from)
        .context("usage: stage_protocol_v1_source_fixtures <source-root> <fresh-destination>")?;
    let destination = args
        .next()
        .map(PathBuf::from)
        .context("usage: stage_protocol_v1_source_fixtures <source-root> <fresh-destination>")?;
    ensure!(
        args.next().is_none(),
        "usage: stage_protocol_v1_source_fixtures <source-root> <fresh-destination>"
    );
    ensure!(!destination.exists(), "destination already exists");
    fs::create_dir(&destination)?;

    currentize_native_corpus(&source_root, &destination)?;
    currentize_approved_schedule(&source_root, &destination)?;
    currentize_governance_bip39(&source_root, &destination)?;
    currentize_governance_raw(&source_root, &destination)?;
    currentize_native_immediate(&source_root, &destination)?;
    Ok(())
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
        let request =
            decode_legacy_signing_request(&fs::read(&request_path)?, account.account_commitment)?;
        let request_bytes = Message::SigningRequest(request.clone()).encode()?;
        let response = decode_legacy_signing_response(&fs::read(&response_path)?, &request)?;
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
        let request = decode_legacy_signing_request(
            &fs::read(&request_path)?,
            account_export.account_commitment,
        )?;
        let request_bytes = Message::SigningRequest(request.clone()).encode()?;
        let response = decode_legacy_signing_response(&fs::read(&response_path)?, &request)?;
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
            let request =
                decode_legacy_signing_request(&fs::read(&path)?, account.account_commitment)?;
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

fn decode_legacy_signing_request(
    bytes: &[u8],
    expected_account: AccountCommitment,
) -> Result<SigningRequest> {
    let mut decoder = LegacyDecoder::new(bytes);
    ensure!(decoder.array()? == 7, "legacy signing request shape");
    ensure!(decoder.u8()? == 1, "legacy signing request version");
    ensure!(decoder.u8()? == 2, "legacy signing request kind");
    let request_id = RequestId(read_fixed::<32>(&mut decoder)?);
    let network = NetworkId::try_from(decoder.u8()?)?;
    let account = AccountCommitment::new(read_fixed::<32>(&mut decoder)?);
    ensure!(
        account == expected_account,
        "legacy request account differs"
    );
    let pczt = decoder.bytes()?.to_vec();
    let _legacy_digest = read_fixed::<32>(&mut decoder)?;
    ensure!(
        decoder.position() == bytes.len(),
        "legacy request trailing bytes"
    );
    Ok(SigningRequest::new(request_id, network, account, pczt)?)
}

fn decode_legacy_signing_response(
    bytes: &[u8],
    request: &SigningRequest,
) -> Result<SigningResponse> {
    let mut decoder = LegacyDecoder::new(bytes);
    ensure!(decoder.array()? == 7, "legacy signing response shape");
    ensure!(decoder.u8()? == 1, "legacy signing response version");
    ensure!(decoder.u8()? == 3, "legacy signing response kind");
    let request_id = RequestId(read_fixed::<32>(&mut decoder)?);
    let account = AccountCommitment::new(read_fixed::<32>(&mut decoder)?);
    let _legacy_digest = read_fixed::<32>(&mut decoder)?;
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
    ensure!(
        request_id == request.request_id,
        "legacy response request differs"
    );
    ensure!(
        account == request.account_commitment,
        "legacy response account differs"
    );
    Ok(SigningResponse::new(
        request_id,
        account,
        request.request_digest,
        review_hash,
        signatures,
    )?)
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
