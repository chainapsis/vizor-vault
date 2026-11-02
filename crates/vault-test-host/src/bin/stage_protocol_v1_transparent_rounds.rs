//! Host-only restaging for retained transparent and TEX fixture families.
//!
//! The retained corpus is decoded with the current protocol-v1 maps. The
//! original PCZT leaves, proofs, and signatures remain immutable while review
//! bindings and response envelopes are regenerated from the current SDK.
//! This binary is not linked into the SDK, Vault, or Companion.

use std::{
    fs,
    path::{Path, PathBuf},
};

use anyhow::{Context, Result, bail, ensure};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use vault_core::{
    native_operation::NativeSigningRoundLimits,
    native_vault::{VaultDraft, VaultMaterial},
    spend_v2::SpendPolicyV2,
};
use vault_protocol::{
    Message, NetworkId, ReviewHash, SigningResponse, UrMessageType, encode_ur_fragments,
    signing_round::{
        AcceptedPrefixDigest, SigningRoundRequest, SigningRoundResponse, SigningRoundResponseItem,
    },
};
use zcash_keys::keys::UnifiedFullViewingKey;
use zcash_protocol::consensus::Network;

const FAMILIES: [&str; 2] = [
    "fixtures/transparent-operations",
    "fixtures/transparent-tex-operations",
];

fn main() -> Result<()> {
    let mut args = std::env::args_os().skip(1);
    let source_root = args
        .next()
        .map(PathBuf::from)
        .context("usage: stage_protocol_v1_transparent_rounds <source-root> <destination-root>")?;
    let destination_root = args
        .next()
        .map(PathBuf::from)
        .context("usage: stage_protocol_v1_transparent_rounds <source-root> <destination-root>")?;
    ensure!(
        args.next().is_none(),
        "usage: stage_protocol_v1_transparent_rounds <source-root> <destination-root>"
    );
    ensure!(source_root.is_dir(), "source root does not exist");
    fs::create_dir_all(&destination_root)?;

    for relative in FAMILIES {
        stage_family(
            &source_root.join(relative),
            &destination_root.join(relative),
        )?;
    }
    Ok(())
}

fn stage_family(source: &Path, destination: &Path) -> Result<()> {
    ensure!(
        source.is_dir(),
        "missing source family: {}",
        source.display()
    );
    ensure!(
        !destination.exists(),
        "destination family already exists: {}",
        destination.display()
    );
    copy_tree(source, destination)?;

    let mut entries = fs::read_dir(source)?.collect::<std::io::Result<Vec<_>>>()?;
    entries.sort_by_key(|entry| entry.file_name());
    let mut summaries = Vec::new();
    for entry in entries {
        if !entry.file_type()?.is_dir() {
            continue;
        }
        let source_fixture = entry.path();
        if !source_fixture.join("manifest.json").is_file() {
            continue;
        }
        stage_fixture(&source_fixture, &destination.join(entry.file_name()))?;
        summaries.push(read_json(
            &destination.join(entry.file_name()).join("manifest.json"),
        )?);
    }
    fs::write(
        destination.join("summary.json"),
        serde_json::to_vec_pretty(&summaries)?,
    )?;
    Ok(())
}

fn stage_fixture(source: &Path, destination: &Path) -> Result<()> {
    let manifest_path = destination.join("manifest.json");
    let mut manifest = read_json(&manifest_path)?;
    let label = manifest["fixture"].as_str().context("fixture label")?;
    let network = parse_network(manifest["network"].as_str().context("fixture network")?)?;
    let producer = &manifest["producer_manifest"];
    ensure!(
        producer["mnemonic_entropy_hex"].as_str() == Some("00".repeat(32).as_str()),
        "{label}: unexpected public mnemonic entropy"
    );

    let material = public_vault(network)?;
    let account = material
        .account_export()
        .map_err(|_| anyhow::anyhow!("{label}: derive account export"))?;
    let producer_ufvk = producer["canonical_ufvk"]
        .as_str()
        .context("producer canonical UFVK")?;
    verify_legacy_account_provenance(label, producer, producer_ufvk, &account)?;
    let account_bytes = Message::AccountExport(account.clone()).encode()?;
    let Message::AccountExport(source_account) = Message::decode_for_ur_type(
        UrMessageType::Account.as_str(),
        &fs::read(source.join("account.cbor"))?,
    )?
    else {
        bail!("{label}: retained account has the wrong message type");
    };
    ensure!(
        source_account.network == network,
        "{label}: retained account envelope network differs"
    );
    ensure!(
        source_account.account_index == account.account_index,
        "{label}: retained account envelope index differs"
    );
    ensure!(
        source_account.seed_fingerprint == account.seed_fingerprint,
        "{label}: retained account envelope fingerprint differs"
    );
    ensure!(
        source_account.canonical_ufvk == account.canonical_ufvk,
        "{label}: retained account envelope O+T UFVK differs"
    );
    ensure!(
        source_account.account_commitment == account.account_commitment,
        "{label}: retained account envelope is not bound to the current O+T projection"
    );

    let request = SigningRoundRequest::decode(&fs::read(source.join("request.cbor"))?)
        .with_context(|| format!("{label}: decode retained round request"))?;
    ensure!(request.network() == network, "{label}: network differs");
    ensure!(
        request.account_commitment() == account.account_commitment,
        "{label}: retained round is not bound to the O+T account projection"
    );
    let source_response = SigningRoundResponse::decode(&fs::read(source.join("response.cbor"))?)
        .with_context(|| format!("{label}: decode retained round response"))?;
    ensure!(
        source_response.operation_id() == request.operation_id(),
        "{label}: operation response identity differs"
    );
    ensure!(
        source_response.account_commitment() == account.account_commitment,
        "{label}: operation response account differs"
    );
    ensure!(
        source_response.children().len() == request.children().len(),
        "{label}: operation response count differs"
    );

    // The current validator, rather than the removed wrapper, is the authority
    // for aggregate and member review hashes and the accepted-prefix digest.
    let identity = material
        .process_viewing_identity()
        .map_err(|_| anyhow::anyhow!("{label}: derive process viewing identity"))?;
    let prepared = identity
        .prepare_signing_round_zero(
            SpendPolicyV2::provisional(network),
            request.clone(),
            round_limits()?,
        )
        .map_err(|error| anyhow::anyhow!("{label}: current round validation: {error:?}"))?;
    let aggregate_review_hash = ReviewHash::new(*prepared.review().binding().as_bytes());
    let prefix = AcceptedPrefixDigest::new(prepared.projected_prefix_digest());
    let member_review_hashes = prepared
        .member_reviews_with_hashes()
        .map(|(ordinal, _, hash)| (ordinal, hash))
        .collect::<Vec<_>>();

    let mut response_items = Vec::with_capacity(request.children().len());
    for (ordinal, ((request_child, source_item), (review_ordinal, review_hash))) in request
        .children()
        .iter()
        .zip(source_response.children())
        .zip(member_review_hashes)
        .enumerate()
    {
        let request = request_child.request();
        let source = source_item.response();
        ensure!(
            source_item.global_ordinal() == request_child.global_ordinal()
                && source.request_id == request.request_id,
            "{label}: response child identity differs"
        );
        ensure!(
            review_ordinal == u32::try_from(ordinal)?,
            "{label}: validator review ordinal differs"
        );
        let response = SigningResponse::new(
            request.request_id,
            account.account_commitment,
            request.request_digest,
            review_hash,
            source.signatures.clone(),
        )?;
        response_items.push(SigningRoundResponseItem::new(review_ordinal, response));
    }
    let response =
        SigningRoundResponse::new(&request, aggregate_review_hash, prefix, response_items)?;

    let request_message = Message::SigningRoundRequest(Box::new(request));
    let response_message = Message::SigningRoundResponse(Box::new(response));
    let request_bytes = request_message.encode()?;
    let response_bytes = response_message.encode()?;
    let request_frames = serde_json::to_vec_pretty(&encode_ur_fragments(&request_message)?)?;

    fs::write(destination.join("account.cbor"), &account_bytes)?;
    fs::write(destination.join("request.cbor"), &request_bytes)?;
    fs::write(destination.join("response.cbor"), &response_bytes)?;
    fs::write(destination.join("request-frames.json"), &request_frames)?;
    let review_path = destination.join("review.json");
    let mut review = read_json(&review_path)?;
    review["account_commitment"] = json!(account.account_commitment.as_bytes());
    let review_bytes = pretty(&review)?;
    fs::write(&review_path, &review_bytes)?;

    manifest["files"]["account.cbor"] = descriptor(&account_bytes);
    manifest["files"]["request.cbor"] = descriptor(&request_bytes);
    manifest["files"]["response.cbor"] = descriptor(&response_bytes);
    manifest["files"]["request-frames.json"] = descriptor(&request_frames);
    manifest["files"]["review.json"] = descriptor(&review_bytes);
    manifest["producer_manifest"]["canonical_ufvk"] = json!(account.canonical_ufvk);
    let object = manifest
        .as_object_mut()
        .context("fixture manifest object")?;
    object.remove("request_kind");
    manifest["account_ur_type"] = json!(UrMessageType::Account.as_str());
    manifest["request_ur_type"] = json!(UrMessageType::RoundRequest.as_str());
    manifest["response_ur_type"] = json!(UrMessageType::RoundResponse.as_str());
    manifest["protocol_v1_transition"] = json!({
        "source": "removed unreleased kind-15 wrapper",
        "account": "current semantic Orchard-plus-P2PKH account export",
        "request": "current one-round logical signing request over exact retained PCZT leaves",
        "response": "retained valid signatures rebound to current validator review and round hashes"
    });
    fs::write(&manifest_path, pretty(&manifest)?)?;
    Ok(())
}

fn public_vault(network: NetworkId) -> Result<VaultMaterial> {
    // Published BIP39 256-bit entropy-zero vector: 23 `abandon`, then `art`.
    let mut words = [0_u16; 24];
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(&words, network)
        .map_err(|_| anyhow::anyhow!("restore public BIP39 fixture"))?;
    let answers = draft
        .confirmation_positions()
        .iter()
        .map(|position| words[*position as usize])
        .collect::<Vec<_>>();
    draft
        .confirm(&answers)
        .map_err(|_| anyhow::anyhow!("confirm public BIP39 fixture"))
}

fn round_limits() -> Result<NativeSigningRoundLimits> {
    NativeSigningRoundLimits::new(64, 4096, 64, 8 * 1024 * 1024, 8 * 1024 * 1024, 64)
        .map_err(|error| anyhow::anyhow!("construct fixture limits: {error:?}"))
}

fn verify_legacy_account_provenance(
    label: &str,
    producer: &Value,
    producer_ufvk: &str,
    current: &vault_protocol::AccountExport,
) -> Result<()> {
    ensure!(
        producer["account_index"].as_u64() == Some(u64::from(current.account_index)),
        "{label}: producer account index differs"
    );
    ensure!(
        producer["seed_fingerprint_hex"].as_str()
            == Some(hex::encode(current.seed_fingerprint.as_bytes()).as_str()),
        "{label}: producer seed fingerprint differs"
    );

    let params = match current.network {
        NetworkId::Mainnet => Network::MainNetwork,
        NetworkId::Testnet => Network::TestNetwork,
    };
    let legacy = UnifiedFullViewingKey::decode(&params, producer_ufvk)
        .map_err(|error| anyhow::anyhow!("{label}: decode producer O+S+T UFVK: {error}"))?;
    let projected = UnifiedFullViewingKey::decode(&params, &current.canonical_ufvk)
        .map_err(|error| anyhow::anyhow!("{label}: decode current O+T UFVK: {error}"))?;
    let legacy_orchard = legacy
        .orchard()
        .context("producer UFVK has no Orchard component")?;
    let projected_orchard = projected
        .orchard()
        .context("current UFVK has no Orchard component")?;
    ensure!(
        legacy_orchard.to_bytes() == projected_orchard.to_bytes(),
        "{label}: producer Orchard component differs"
    );
    let legacy_transparent: [u8; 65] = legacy
        .transparent()
        .context("producer UFVK has no transparent component")?
        .serialize()
        .try_into()
        .map_err(|_| anyhow::anyhow!("{label}: producer transparent key length"))?;
    let projected_transparent: [u8; 65] = projected
        .transparent()
        .context("current UFVK has no transparent component")?
        .serialize()
        .try_into()
        .map_err(|_| anyhow::anyhow!("{label}: current transparent key length"))?;
    ensure!(
        legacy_transparent == projected_transparent,
        "{label}: producer transparent component differs"
    );
    ensure!(
        producer["transparent_account_pubkey_hex"].as_str()
            == Some(hex::encode(projected_transparent).as_str()),
        "{label}: producer transparent account key differs"
    );
    Ok(())
}

fn parse_network(value: &str) -> Result<NetworkId> {
    match value {
        "mainnet" => Ok(NetworkId::Mainnet),
        "testnet" => Ok(NetworkId::Testnet),
        _ => bail!("unsupported network {value}"),
    }
}

fn descriptor(bytes: &[u8]) -> Value {
    json!({"bytes": bytes.len(), "sha256": hex::encode(Sha256::digest(bytes))})
}

fn read_json(path: &Path) -> Result<Value> {
    serde_json::from_slice(&fs::read(path)?).with_context(|| format!("parse {}", path.display()))
}

fn pretty(value: &Value) -> Result<Vec<u8>> {
    Ok(serde_json::to_vec_pretty(value)?)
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
