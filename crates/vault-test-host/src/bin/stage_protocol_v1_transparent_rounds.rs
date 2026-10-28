//! Host-only transition for retained transparent and TEX fixture families.
//!
//! The unreleased source corpus used a removed kind-15 wrapper. This binary is
//! the only compatibility reader: it extracts the exact PCZT leaves and their
//! signatures, then emits current protocol-v1 account and signing-round maps.
//! It is not linked into the SDK, Vault, or Companion.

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
    AccountCommitment, ActionSignature, Message, NetworkId, PoolId, RequestId, ReviewHash,
    SeedFingerprint, SigningRequest, SigningResponse, UrMessageType, encode_ur_fragments,
    logical_manifest::{
        LogicalManifestChild, LogicalManifestEdge, LogicalManifestRound, LogicalOperationId,
        LogicalSigningManifest,
    },
    signing_round::{
        AcceptedPrefixDigest, SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse,
        SigningRoundResponseItem,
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
    let legacy_account = decode_legacy_account_export(&fs::read(source.join("account.cbor"))?)
        .with_context(|| format!("{label}: decode retained account envelope"))?;
    ensure!(
        legacy_account.network == network,
        "{label}: retained account envelope network differs"
    );
    ensure!(
        legacy_account.account_index == account.account_index,
        "{label}: retained account envelope index differs"
    );
    ensure!(
        legacy_account.seed_fingerprint == account.seed_fingerprint,
        "{label}: retained account envelope fingerprint differs"
    );
    ensure!(
        legacy_account.canonical_ufvk == account.canonical_ufvk,
        "{label}: retained account envelope O+T UFVK differs"
    );
    ensure!(
        legacy_account.account_commitment == account.account_commitment,
        "{label}: retained account envelope is not bound to the current O+T projection"
    );

    let legacy_request = decode_legacy_operation_request(&fs::read(source.join("request.cbor"))?)
        .with_context(|| format!("{label}: decode removed request"))?;
    ensure!(
        legacy_request.network == network,
        "{label}: network differs"
    );
    ensure!(
        legacy_request.account_commitment == account.account_commitment,
        "{label}: removed wrapper is not bound to the retained O+T account projection"
    );
    let legacy_response =
        decode_legacy_operation_response(&fs::read(source.join("response.cbor"))?)
            .with_context(|| format!("{label}: decode removed response"))?;
    ensure!(
        legacy_response.operation_id == legacy_request.operation_id,
        "{label}: operation response identity differs"
    );
    ensure!(
        legacy_response.account_commitment == account.account_commitment,
        "{label}: operation response account differs"
    );
    ensure!(
        legacy_response.children.len() == legacy_request.transactions.len(),
        "{label}: operation response count differs"
    );

    let children = legacy_request
        .transactions
        .iter()
        .map(|transaction| {
            SigningRequest::new(
                transaction.request_id,
                network,
                account.account_commitment,
                transaction.pczt.clone(),
            )
        })
        .collect::<Result<Vec<_>, _>>()?;
    let manifest_children = children
        .iter()
        .enumerate()
        .map(|(ordinal, request)| {
            Ok(LogicalManifestChild::new(
                u32::try_from(ordinal)?,
                request.request_id,
                request.request_digest,
            ))
        })
        .collect::<Result<Vec<_>>>()?;
    let edges = legacy_request
        .edge
        .map(|edge| {
            vec![LogicalManifestEdge::new(
                0,
                PoolId::Transparent,
                edge.parent_output_index,
                1,
                PoolId::Transparent,
                edge.child_input_index,
            )]
        })
        .unwrap_or_default();
    let logical_manifest = LogicalSigningManifest::new(
        LogicalOperationId::new(*legacy_request.operation_id.as_bytes()),
        network,
        account.account_commitment,
        manifest_children,
        vec![LogicalManifestRound::new(
            0,
            0,
            u32::try_from(children.len())?,
        )],
        edges,
    )?;
    let request = SigningRoundRequest::round_zero(
        logical_manifest,
        children
            .iter()
            .cloned()
            .enumerate()
            .map(|(ordinal, request)| {
                Ok(SigningRoundRequestChild::new(
                    u32::try_from(ordinal)?,
                    request,
                ))
            })
            .collect::<Result<Vec<_>>>()?,
    )?;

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

    let mut response_items = Vec::with_capacity(children.len());
    for (ordinal, ((request, legacy), (review_ordinal, review_hash))) in children
        .iter()
        .zip(legacy_response.children)
        .zip(member_review_hashes)
        .enumerate()
    {
        ensure!(
            legacy.request_id == request.request_id,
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
            legacy.signatures,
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

#[derive(Debug)]
struct LegacyOperationRequest {
    operation_id: RequestId,
    network: NetworkId,
    account_commitment: AccountCommitment,
    transactions: Vec<LegacyOperationTransaction>,
    edge: Option<LegacyOperationEdge>,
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
struct LegacyOperationTransaction {
    request_id: RequestId,
    pczt: Vec<u8>,
}

#[derive(Clone, Copy, Debug)]
struct LegacyOperationEdge {
    parent_output_index: u32,
    child_input_index: u32,
}

#[derive(Debug)]
struct LegacyOperationResponse {
    operation_id: RequestId,
    account_commitment: AccountCommitment,
    children: Vec<LegacySigningResponse>,
}

#[derive(Debug)]
struct LegacySigningResponse {
    request_id: RequestId,
    account_commitment: AccountCommitment,
    signatures: Vec<ActionSignature>,
}

fn decode_legacy_account_export(bytes: &[u8]) -> Result<LegacyAccountExport> {
    let mut outer = LegacyDecoder::new(bytes);
    ensure!(outer.array()? == 3, "legacy account envelope shape");
    ensure!(outer.u8()? == 1, "legacy account envelope version");
    ensure!(outer.u8()? == 9, "legacy account envelope kind");
    let payload = outer.bytes()?;
    ensure!(
        outer.position() == bytes.len(),
        "legacy account envelope trailing bytes"
    );

    let mut decoder = LegacyDecoder::new(payload);
    ensure!(decoder.array()? == 7, "legacy account export shape");
    ensure!(decoder.u8()? == 1, "legacy account export version");
    ensure!(decoder.u8()? == 1, "legacy account export kind");
    let network = NetworkId::try_from(decoder.u8()?)?;
    let account_index = decoder.u32()?;
    let seed_fingerprint = SeedFingerprint::new(read_fixed::<32>(&mut decoder)?);
    let canonical_ufvk = decoder.text()?.to_owned();
    let account_commitment = AccountCommitment::new(read_fixed::<32>(&mut decoder)?);
    ensure!(
        decoder.position() == payload.len(),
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

fn decode_legacy_operation_request(bytes: &[u8]) -> Result<LegacyOperationRequest> {
    let mut decoder = LegacyDecoder::new(bytes);
    ensure!(decoder.array()? == 10, "legacy operation request shape");
    ensure!(decoder.u8()? == 1, "legacy operation request version");
    ensure!(decoder.u8()? == 15, "legacy operation request kind");
    let operation_id = RequestId(read_fixed::<32>(&mut decoder)?);
    let network = NetworkId::try_from(decoder.u8()?)?;
    let account_commitment = AccountCommitment::new(read_fixed::<32>(&mut decoder)?);
    let _context_commitment = read_fixed::<32>(&mut decoder)?;
    let count = decoder.array()?;
    ensure!((1..=2).contains(&count), "legacy operation member count");
    let mut transactions = Vec::with_capacity(count);
    for _ in 0..count {
        ensure!(decoder.array()? == 2, "legacy operation member shape");
        transactions.push(LegacyOperationTransaction {
            request_id: RequestId(read_fixed::<32>(&mut decoder)?),
            pczt: decoder.bytes()?.to_vec(),
        });
    }
    let edge = if decoder.is_null()? {
        decoder.null()?;
        None
    } else {
        ensure!(decoder.array()? == 2, "legacy operation edge shape");
        Some(LegacyOperationEdge {
            parent_output_index: decoder.u32()?,
            child_input_index: decoder.u32()?,
        })
    };
    if decoder.is_null()? {
        decoder.null()?;
    } else {
        let _legacy_tex_source_restriction = decoder.text()?;
    }
    let _operation_digest = read_fixed::<32>(&mut decoder)?;
    ensure!(
        decoder.position() == bytes.len(),
        "legacy request trailing bytes"
    );
    Ok(LegacyOperationRequest {
        operation_id,
        network,
        account_commitment,
        transactions,
        edge,
    })
}

fn decode_legacy_operation_response(bytes: &[u8]) -> Result<LegacyOperationResponse> {
    let mut decoder = LegacyDecoder::new(bytes);
    ensure!(decoder.array()? == 8, "legacy operation response shape");
    ensure!(decoder.u8()? == 1, "legacy operation response version");
    ensure!(decoder.u8()? == 16, "legacy operation response kind");
    let operation_id = RequestId(read_fixed::<32>(&mut decoder)?);
    let account_commitment = AccountCommitment::new(read_fixed::<32>(&mut decoder)?);
    let _context = read_fixed::<32>(&mut decoder)?;
    let _operation_digest = read_fixed::<32>(&mut decoder)?;
    let _aggregate_review = read_fixed::<32>(&mut decoder)?;
    let count = decoder.array()?;
    ensure!((1..=2).contains(&count), "legacy operation response count");
    let mut children = Vec::with_capacity(count);
    for _ in 0..count {
        let child = decode_legacy_signing_response(decoder.bytes()?)?;
        ensure!(
            child.account_commitment == account_commitment,
            "legacy child response account differs"
        );
        children.push(child);
    }
    ensure!(
        decoder.position() == bytes.len(),
        "legacy response trailing bytes"
    );
    Ok(LegacyOperationResponse {
        operation_id,
        account_commitment,
        children,
    })
}

fn decode_legacy_signing_response(bytes: &[u8]) -> Result<LegacySigningResponse> {
    let mut decoder = LegacyDecoder::new(bytes);
    ensure!(decoder.array()? == 7, "legacy signing response shape");
    ensure!(decoder.u8()? == 1, "legacy signing response version");
    ensure!(decoder.u8()? == 3, "legacy signing response kind");
    let request_id = RequestId(read_fixed::<32>(&mut decoder)?);
    let account_commitment = AccountCommitment::new(read_fixed::<32>(&mut decoder)?);
    let _request_digest = read_fixed::<32>(&mut decoder)?;
    let _review_hash = read_fixed::<32>(&mut decoder)?;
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
        "legacy child response trailing bytes"
    );
    Ok(LegacySigningResponse {
        request_id,
        account_commitment,
        signatures,
    })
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

fn read_fixed<const N: usize>(decoder: &mut LegacyDecoder<'_>) -> Result<[u8; N]> {
    decoder
        .bytes()?
        .try_into()
        .map_err(|_| anyhow::anyhow!("expected {N} bytes"))
}

/// Minimal reader for the removed fixed-array envelope. It is intentionally
/// not a reusable protocol decoder.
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
        u8::try_from(self.unsigned()?).context("legacy u8")
    }

    fn u32(&mut self) -> Result<u32> {
        u32::try_from(self.unsigned()?).context("legacy u32")
    }

    fn bytes(&mut self) -> Result<&'a [u8]> {
        let (major, value) = self.head()?;
        ensure!(major == 2, "legacy value is not bytes");
        self.take(usize::try_from(value).context("legacy byte length")?)
    }

    fn text(&mut self) -> Result<&'a str> {
        let (major, value) = self.head()?;
        ensure!(major == 3, "legacy value is not text");
        std::str::from_utf8(self.take(usize::try_from(value).context("legacy text length")?)?)
            .context("legacy UTF-8 text")
    }

    fn unsigned(&mut self) -> Result<u64> {
        let (major, value) = self.head()?;
        ensure!(major == 0, "legacy value is not unsigned");
        Ok(value)
    }

    fn is_null(&self) -> Result<bool> {
        Ok(*self
            .bytes
            .get(self.position)
            .context("truncated legacy value")?
            == 0xf6)
    }

    fn null(&mut self) -> Result<()> {
        ensure!(self.is_null()?, "legacy value is not null");
        self.position += 1;
        Ok(())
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

    fn take(&mut self, length: usize) -> Result<&'a [u8]> {
        let end = self
            .position
            .checked_add(length)
            .context("legacy range overflow")?;
        let value = self
            .bytes
            .get(self.position..end)
            .context("truncated legacy value")?;
        self.position = end;
        Ok(value)
    }

    fn take_array<const N: usize>(&mut self) -> Result<[u8; N]> {
        Ok(self
            .take(N)?
            .try_into()
            .expect("slice length checked by take"))
    }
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
