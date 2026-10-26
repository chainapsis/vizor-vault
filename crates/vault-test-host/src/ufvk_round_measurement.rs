//! Host-only signing-round measurements built from public viewing data.
//!
//! The generated notes are synthetic and absent from chain state. This module
//! never accepts or derives spending material while generating requests.

use std::{
    collections::BTreeMap,
    fs::{self, File, OpenOptions},
    io::{Read, Write},
    path::{Component, Path, PathBuf},
    time::Duration,
};

use anyhow::{Context, Result, bail, ensure};
use incrementalmerkletree::Retention;
use orchard::tree::MerkleHashOrchard;
use pczt::{
    Pczt,
    roles::{
        creator::Creator,
        io_finalizer::IoFinalizer,
        signer::{Signer, SpendAuthSignature},
        updater::Updater,
    },
};
use rand::{SeedableRng, rngs::StdRng};
use serde::{Deserialize, Serialize};
use serde_json::json;
use shardtree::{ShardTree, store::memory::MemoryShardStore};
use vault_core::{
    AccountContext,
    native_vault::VaultDraft,
    signing_round_verification::{self as rounds, SigningRoundLimits},
    spend_v2::{SpendPolicyV2, preflight_spend_v2},
    transparent_operation::TransparentOperationContext,
};
use vault_protocol::{
    AccountCapabilities, AccountExport, AccountPairingEnvelopeV1, MAX_ENVELOPE_BYTES,
    MAX_PCZT_BYTES, MAX_SEQUENCE_NUMBER, MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES,
    MAX_SIGNING_ROUND_MEMBERS, MAX_SIGNING_ROUND_REQUEST_CUMULATIVE_UR_BYTES,
    MAX_SIGNING_ROUND_REQUEST_INGEST_ATTEMPTS, MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS,
    MAX_SIGNING_ROUND_REQUEST_UNIQUE_FRAGMENTS, MAX_UR_FRAGMENT_BYTES, Message, NetworkId, PoolId,
    RequestId, SeedFingerprint, SigningRequest, SigningResponse, UrFragmentEncoder, UrReassembler,
    logical_manifest::{
        LogicalManifestChild, LogicalManifestRound, LogicalOperationId, LogicalSigningManifest,
    },
    signing_round::{
        SigningRoundRequest, SigningRoundRequestChild, SigningRoundRequestReassembler,
        SigningRoundRequestReceiveStatus, SigningRoundResponseReassembler,
        SigningRoundResponseReceiveStatus,
    },
};
use zcash_keys::{address::UnifiedAddress, keys::UnifiedFullViewingKey};
use zcash_note_encryption::try_note_decryption;
use zcash_primitives::transaction::{
    builder::{BuildConfig, Builder, BundlePadding, PcztResult},
    fees::zip317,
};
use zcash_protocol::{
    consensus::{BranchId, Network, NetworkConstants, Parameters},
    memo::{Memo, MemoBytes},
    value::Zatoshis,
};

use crate::fixture::{synthetic_nu6_3_target_height, txid_from_io_finalized_pczt};

#[cfg(test)]
use vault_core::spend_v2::ReviewPoolV2;
#[cfg(test)]
use vault_protocol::ActionSignature;
#[cfg(test)]
use vault_protocol::signing_round::{
    AcceptedPrefixDigest, SigningRoundResponse, SigningRoundResponseItem,
};

const TARGET_MEMBERS: usize = 40;
const TARGET_SIGNATURES: usize = 96;
const COMPARATIVE_MEMBERS: usize = 8;
const COMPARATIVE_SIGNATURES: usize = 24;
const FRAGMENT_DATA_BYTES: usize = 400;
const MAX_ACCOUNT_INPUT_BYTES: usize = 16 * 1024;
const INPUT_VALUE: u64 = 1_000_000;
const PAYMENT_VALUE: u64 = 200_000;
const MARGINAL_FEE: u64 = 5_000;
const PUBLIC_RECIPIENT_SEED: [u8; 32] = [0x45; 32];

#[derive(Clone)]
struct Member {
    original: Vec<u8>,
    signer: Vec<u8>,
    request: SigningRequest,
    required_signatures: usize,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ShapeMetadata {
    pub name: String,
    pub requested_members: usize,
    pub requested_signatures: usize,
    pub actual_members: usize,
    pub actual_signatures: usize,
    pub combined_pczt_bytes: usize,
    pub request_bytes: usize,
    pub response_projected_bytes: usize,
    pub response_projected_primary_frames: usize,
    pub request_source_frames: usize,
    pub request_redundant_frames: usize,
    pub request_total_frames: usize,
    pub request_cumulative_ur_bytes: usize,
    pub exact_requested_shape: bool,
    pub obstruction: Option<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct OriginalMetadata {
    ordinal: usize,
    path: String,
    bytes: usize,
    signer_pczt_bytes: usize,
    required_signatures: usize,
}

pub struct GeneratedShape {
    request: SigningRoundRequest,
    members: Vec<Member>,
    metadata: ShapeMetadata,
    frames: Vec<String>,
}

pub struct GeneratedMeasurement {
    pairing: AccountPairingEnvelopeV1,
    target: GeneratedShape,
    comparative: GeneratedShape,
}

pub(crate) struct PublicSourcePartRound {
    pub pairing: AccountPairingEnvelopeV1,
    pub request: SigningRoundRequest,
    pub review_oracle: serde_json::Value,
    pub member_count: usize,
    pub required_signatures: usize,
}

/// Builds the source-part fixture from the same public, paired Orchard and
/// transparent account used by the canonical signing-round corpus. The
/// synthetic transactions are generated from viewing data only.
pub(crate) fn public_testnet_source_part_round() -> Result<PublicSourcePartRound> {
    let bytes = include_bytes!(
        "../../vault-core/tests/fixtures/signing-round-v1/testnet/base-owned-transparent-two-round/account-pairing.cbor"
    );
    let Message::AccountPairingEnvelopeV1(pairing) = Message::decode(bytes)? else {
        bail!("public source-part pairing has the wrong message kind")
    };
    ensure!(
        Message::AccountPairingEnvelopeV1(pairing.clone()).encode()? == bytes,
        "public source-part pairing is not canonical"
    );
    let pairing = *pairing;
    let mut words = [0_u16; 24];
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(&words, NetworkId::Testnet)
        .map_err(|error| anyhow::anyhow!("restore public reference wallet: {error:?}"))?;
    let answers = draft
        .confirmation_positions()
        .iter()
        .map(|position| words[*position as usize])
        .collect::<Vec<_>>();
    let material = draft
        .confirm(&answers)
        .map_err(|error| anyhow::anyhow!("confirm public reference wallet: {error:?}"))?;
    let reference_account = material
        .paired_account_export()
        .map_err(|error| anyhow::anyhow!("export public reference account: {error:?}"))?;
    let reference_pairing = material
        .account_pairing_envelope(reference_account)
        .map_err(|error| anyhow::anyhow!("pair public reference account: {error:?}"))?;
    ensure!(
        Message::AccountPairingEnvelopeV1(Box::new(reference_pairing)).encode()? == bytes,
        "canonical pairing does not match the app E2E public BIP39 reference wallet"
    );
    // The canonical 40/96 mainnet measurement is 201 bytes above the common
    // envelope limit when rebuilt with longer Testnet unified addresses. Keep
    // the same builder and 3/2-signature distribution, dropping only the last
    // two-signature member so the request remains a valid production envelope.
    const MEMBERS: usize = TARGET_MEMBERS - 1;
    const SIGNATURES: usize = TARGET_SIGNATURES - 2;
    let counts = (0..MEMBERS)
        .map(|index| if index < 16 { 3 } else { 2 })
        .collect::<Vec<_>>();
    let shape = build_shape(
        &pairing,
        "source-part",
        MEMBERS,
        counts,
        MEMBERS,
        SIGNATURES,
        Some("40/96 Testnet encoding exceeds the common envelope limit".to_owned()),
    )?;
    let review_oracle = source_part_review_oracle(&pairing, &shape)?;
    Ok(PublicSourcePartRound {
        pairing,
        request: shape.request,
        review_oracle,
        member_count: shape.metadata.actual_members,
        required_signatures: shape.metadata.actual_signatures,
    })
}

fn source_part_review_oracle(
    pairing: &AccountPairingEnvelopeV1,
    shape: &GeneratedShape,
) -> Result<serde_json::Value> {
    let context = TransparentOperationContext::from_pairing(pairing)
        .map_err(|error| anyhow::anyhow!("pairing context: {error:?}"))?;
    let prepared = rounds::prepare_round_zero(
        &context,
        SpendPolicyV2::provisional(pairing.base_account.network),
        shape.request.clone(),
        limits(),
    )
    .map_err(|error| anyhow::anyhow!("core round admission: {error:?}"))?;
    let projection = prepared
        .response_projection(FRAGMENT_DATA_BYTES)
        .map_err(|error| anyhow::anyhow!("response projection: {error:?}"))?;
    let children = shape.request.children();
    let first_ordinal = children
        .first()
        .context("source-part round is empty")?
        .global_ordinal();
    let end_ordinal = children
        .last()
        .and_then(|child| child.global_ordinal().checked_add(1))
        .context("source-part round ordinal overflow")?;
    let members = prepared
        .member_reviews()
        .zip(prepared.member_review_hashes())
        .map(|((global_ordinal, member), (hash_ordinal, review_hash))| {
            ensure!(
                global_ordinal == hash_ordinal,
                "source-part review order changed"
            );
            let vault_core::signing_round_verification::SigningMemberReview::Payment(review) =
                member
            else {
                anyhow::bail!("source-part round contains a non-payment member")
            };
            Ok(json!({
                "globalOrdinal": global_ordinal,
                "requestId": hex::encode(review.request_id),
                "requestDigest": hex::encode(review.request_digest),
                "reviewHash": hex::encode(review_hash.as_bytes()),
                "network": match review.network {
                    vault_core::ReviewNetwork::Mainnet => "mainnet",
                    vault_core::ReviewNetwork::Testnet => "testnet",
                },
                "accountCommitment": hex::encode(review.account_commitment),
                "effectHash": hex::encode(review.effect_hash),
                "shieldedSighash": hex::encode(review.shielded_sighash),
                "requiredSignatures": review.required_signatures.iter().map(|signature| json!({
                    "pool": pool_name(match signature.pool {
                        vault_core::spend_v2::ReviewPoolV2::Transparent => PoolId::Transparent,
                        vault_core::spend_v2::ReviewPoolV2::Sapling => PoolId::Sapling,
                        vault_core::spend_v2::ReviewPoolV2::Orchard => PoolId::Orchard,
                        vault_core::spend_v2::ReviewPoolV2::Ironwood => PoolId::Ironwood,
                    }),
                    "actionIndex": signature.action_index,
                })).collect::<Vec<_>>(),
            }))
        })
        .collect::<Result<Vec<_>>>()?;
    Ok(json!({
        "schema": "seal.signing-round-review-oracle.v1",
        "profile": "signing_round_v1",
        "purpose": "payment",
        "operationId": hex::encode(shape.request.operation_id().as_bytes()),
        "manifestDigest": hex::encode(shape.request.manifest_digest().as_bytes()),
        "roundIndex": shape.request.round_index(),
        "roundCount": prepared.round_count(),
        "firstOrdinal": first_ordinal,
        "endOrdinal": end_ordinal,
        "expectedPrefixDigest": shape.request.expected_prefix_digest().map(|value| hex::encode(value.as_bytes())),
        "projectedPrefixDigest": hex::encode(prepared.projected_prefix_digest()),
        "finalRound": prepared.final_round(),
        "reviewBinding": hex::encode(prepared.review().binding().as_bytes()),
        "projectedResponse": {
            "canonicalBytes": projection.canonical_bytes(),
            "fragmentCount": projection.fragment_count(),
        },
        "feeZat": prepared.review().fee_zat(),
        "totalLeavingZat": prepared.review().total_leaving_zat(),
        "pools": prepared.review().pools().iter().map(|pool| json!({
            "pool": pool_name(pool.pool()),
            "inputZat": pool.input_zat(),
            "ownedOutputZat": pool.owned_output_zat(),
            "externalOutputZat": pool.external_output_zat(),
            "netZat": pool.net_zat().to_string(),
        })).collect::<Vec<_>>(),
        "verifiedIntermediates": prepared.review().verified_intermediates().iter().map(|value| json!({
            "parentOrdinal": value.parent_ordinal(),
            "pool": pool_name(value.pool()),
            "actionIndex": value.action_index(),
            "valueZat": value.value_zat(),
        })).collect::<Vec<_>>(),
        "members": members,
    }))
}

fn pool_name(pool: PoolId) -> &'static str {
    match pool {
        PoolId::Transparent => "transparent",
        PoolId::Sapling => "sapling",
        PoolId::Orchard => "orchard",
        PoolId::Ironwood => "ironwood",
    }
}

pub fn read_private_pairing(
    path: &Path,
    expected_network: NetworkId,
) -> Result<AccountPairingEnvelopeV1> {
    let metadata = fs::symlink_metadata(path).context("read account input metadata")?;
    ensure!(
        metadata.file_type().is_file(),
        "account input must be a regular file"
    );
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        ensure!(
            metadata.permissions().mode() & 0o077 == 0,
            "account input must not grant group or other permissions"
        );
    }
    ensure!(
        metadata.len() <= MAX_ACCOUNT_INPUT_BYTES as u64,
        "account input is too large"
    );
    let mut bytes = Vec::with_capacity(metadata.len() as usize);
    File::open(path)?
        .take(MAX_ACCOUNT_INPUT_BYTES as u64 + 1)
        .read_to_end(&mut bytes)?;
    ensure!(
        bytes.len() <= MAX_ACCOUNT_INPUT_BYTES,
        "account input is too large"
    );
    let message = decode_account_input(&bytes, expected_network)?;
    let pairing = match message {
        Message::AccountExport(account) => AccountPairingEnvelopeV1::new(account)?,
        Message::AccountPairingEnvelopeV1(pairing) => *pairing,
        _ => bail!("account input must contain a canonical account export or pairing envelope"),
    };
    ensure!(
        pairing.base_account.network == expected_network,
        "account input network mismatch"
    );
    ensure!(
        pairing.base_account.capabilities.0
            & vault_protocol::AccountCapabilities::SIGN_SHARED_SPEND_V2
            != 0,
        "account input does not declare shared spend signing"
    );
    let canonical = Message::AccountPairingEnvelopeV1(Box::new(pairing.clone())).encode()?;
    ensure!(
        Message::decode(&canonical)?.encode()? == canonical,
        "account pairing is not canonical"
    );
    TransparentOperationContext::from_pairing(&pairing)
        .map_err(|error| anyhow::anyhow!("account pairing context: {error:?}"))?;
    Ok(pairing)
}

fn decode_account_input(bytes: &[u8], expected_network: NetworkId) -> Result<Message> {
    if let Ok(message) = Message::decode(bytes) {
        ensure!(message.encode()? == bytes, "account CBOR is not canonical");
        return Ok(message);
    }
    let text = std::str::from_utf8(bytes)
        .context("account input is neither canonical CBOR nor UTF-8 QR text")?
        .trim();
    if !text.starts_with('[') && !text.starts_with("ur:") && !text.contains('\n') {
        let params = network_params(expected_network);
        UnifiedFullViewingKey::decode(&params, text)
            .map_err(|error| anyhow::anyhow!("decode raw account UFVK: {error}"))?;
        let capabilities = AccountCapabilities::new(
            AccountCapabilities::LEGACY_ORDINARY_MASK | AccountCapabilities::SIGN_SHARED_SPEND_V2,
        )?;
        return Ok(Message::AccountExport(AccountExport::new(
            expected_network,
            0,
            SeedFingerprint::new([0; 32]),
            text.to_owned(),
            capabilities,
        )?));
    }
    let frames: Vec<String> = if text.starts_with('[') {
        serde_json::from_str(text).context("decode account QR JSON array")?
    } else {
        text.lines()
            .map(str::trim)
            .filter(|line| !line.is_empty())
            .map(ToOwned::to_owned)
            .collect()
    };
    ensure!(!frames.is_empty(), "account QR input is empty");
    let mut reassembler = UrReassembler::new();
    for (index, frame) in frames.iter().enumerate() {
        match reassembler.receive(frame, Duration::from_millis(index as u64))? {
            vault_protocol::ReceiveStatus::Incomplete { .. }
            | vault_protocol::ReceiveStatus::Duplicate { .. } => {}
            vault_protocol::ReceiveStatus::Complete(message) => return Ok(message),
        }
    }
    bail!("account QR input did not complete")
}

pub fn generate(pairing: AccountPairingEnvelopeV1) -> Result<GeneratedMeasurement> {
    let target = build_target(&pairing)?;
    let comparative = build_shape(
        &pairing,
        "comparative",
        COMPARATIVE_MEMBERS,
        vec![3; COMPARATIVE_MEMBERS],
        COMPARATIVE_MEMBERS,
        COMPARATIVE_SIGNATURES,
        None,
    )?;
    ensure!(
        comparative.metadata.actual_signatures == COMPARATIVE_SIGNATURES,
        "comparative 8/24 shape changed"
    );
    Ok(GeneratedMeasurement {
        pairing,
        target,
        comparative,
    })
}

fn build_target(pairing: &AccountPairingEnvelopeV1) -> Result<GeneratedShape> {
    let requested_counts = (0..TARGET_MEMBERS)
        .map(|index| if index < 16 { 3 } else { 2 })
        .collect::<Vec<_>>();
    build_shape(
        pairing,
        "target",
        TARGET_MEMBERS,
        requested_counts,
        TARGET_MEMBERS,
        TARGET_SIGNATURES,
        None,
    )
}

fn build_shape(
    pairing: &AccountPairingEnvelopeV1,
    name: &str,
    members: usize,
    counts: Vec<usize>,
    requested_members: usize,
    requested_signatures: usize,
    obstruction: Option<String>,
) -> Result<GeneratedShape> {
    let mut variants = Vec::with_capacity(members);
    for (ordinal, count) in counts.iter().copied().enumerate() {
        let member = build_member(pairing, ordinal, count)?;
        variants.push(BTreeMap::from([(count, member)]));
    }
    build_shape_from_variants(
        pairing,
        name,
        &variants,
        counts,
        requested_members,
        requested_signatures,
        obstruction,
    )
}

fn build_shape_from_variants(
    pairing: &AccountPairingEnvelopeV1,
    name: &str,
    variants: &[BTreeMap<usize, Member>],
    counts: Vec<usize>,
    requested_members: usize,
    requested_signatures: usize,
    obstruction: Option<String>,
) -> Result<GeneratedShape> {
    let members = counts
        .iter()
        .enumerate()
        .map(|(index, count)| variants[index][count].clone())
        .collect::<Vec<_>>();
    let combined_pczt_bytes = members
        .iter()
        .map(|member| member.signer.len())
        .sum::<usize>();
    ensure!(
        combined_pczt_bytes <= MAX_PCZT_BYTES,
        "combined PCZT bytes exceed protocol limit"
    );
    let children = members
        .iter()
        .enumerate()
        .map(|(index, member)| {
            LogicalManifestChild::new(
                index as u32,
                member.request.request_id,
                member.request.request_digest,
            )
        })
        .collect::<Vec<_>>();
    let manifest = LogicalSigningManifest::new(
        operation_id(name),
        pairing.base_account.network,
        pairing.base_account.account_commitment,
        children,
        vec![LogicalManifestRound::new(0, 0, members.len() as u32)],
        vec![],
    )?;
    let request = SigningRoundRequest::round_zero(
        manifest,
        members
            .iter()
            .enumerate()
            .map(|(index, member)| {
                SigningRoundRequestChild::new(index as u32, member.request.clone())
            })
            .collect(),
    )?;
    let request_bytes = request.encode()?;
    ensure!(
        request_bytes.len() <= MAX_ENVELOPE_BYTES,
        "request envelope exceeds protocol limit"
    );
    let context = TransparentOperationContext::from_pairing(pairing)
        .map_err(|error| anyhow::anyhow!("pairing context: {error:?}"))?;
    let prepared = rounds::prepare_round_zero(
        &context,
        SpendPolicyV2::provisional(pairing.base_account.network),
        request.clone(),
        limits(),
    )
    .map_err(|error| anyhow::anyhow!("core round admission: {error:?}"))?;
    let projection = prepared
        .response_projection(FRAGMENT_DATA_BYTES)
        .map_err(|error| anyhow::anyhow!("response projection: {error:?}"))?;
    ensure!(
        projection.fragment_count() <= 32,
        "projected response exceeds 32 primary frames"
    );
    let (frames, source_frames, redundant_frames) = request_frames(&request)?;
    let actual_signatures = members
        .iter()
        .map(|member| member.required_signatures)
        .sum();
    Ok(GeneratedShape {
        request,
        members,
        metadata: ShapeMetadata {
            name: name.to_owned(),
            requested_members,
            requested_signatures,
            actual_members: counts.len(),
            actual_signatures,
            combined_pczt_bytes,
            request_bytes: request_bytes.len(),
            response_projected_bytes: projection.canonical_bytes(),
            response_projected_primary_frames: projection.fragment_count(),
            request_source_frames: source_frames,
            request_redundant_frames: redundant_frames,
            request_total_frames: frames.len(),
            request_cumulative_ur_bytes: frames.iter().map(String::len).sum(),
            exact_requested_shape: counts.len() == requested_members
                && actual_signatures == requested_signatures,
            obstruction,
        },
        frames,
    })
}

fn build_member(
    pairing: &AccountPairingEnvelopeV1,
    ordinal: usize,
    signature_count: usize,
) -> Result<Member> {
    ensure!(
        (1..=3).contains(&signature_count),
        "unsupported measurement signature count"
    );
    let network = pairing.base_account.network;
    let params = network_params(network);
    let ufvk = UnifiedFullViewingKey::decode(&params, &pairing.base_account.canonical_ufvk)
        .map_err(|error| anyhow::anyhow!("decode account UFVK: {error}"))?;
    let fvk = ufvk
        .orchard()
        .context("account UFVK has no Orchard component")?
        .clone();
    let recipient_sk = orchard::keys::SpendingKey::from_zip32_seed(
        &PUBLIC_RECIPIENT_SEED,
        params.network_type().coin_type(),
        zip32::AccountId::ZERO,
    )
    .map_err(|_| anyhow::anyhow!("derive public synthetic recipient"))?;
    let recipient_fvk = orchard::keys::FullViewingKey::from(&recipient_sk);
    let recipient = recipient_fvk.address_at(
        7u32.wrapping_add(ordinal as u32),
        orchard::keys::Scope::External,
    );
    let recipient_address = UnifiedAddress::from_receivers(Some(recipient), None, None)
        .context("form recipient unified address")?
        .encode(&params);
    // Eight three-spend members turn the builder's otherwise padded third
    // output into a second real payment. This keeps the requested 40/96 shape
    // while measuring close to the envelope and source-part boundaries using
    // ordinary validated transaction effects rather than inert metadata.
    let boundary_payment = signature_count == 3 && ordinal < 8;
    let second_recipient = recipient_fvk.address_at(
        107u32.wrapping_add(ordinal as u32),
        orchard::keys::Scope::External,
    );
    let second_recipient_address = boundary_payment
        .then(|| {
            UnifiedAddress::from_receivers(Some(second_recipient), None, None)
                .context("form second recipient unified address")
                .map(|address| address.encode(&params))
        })
        .transpose()?;
    let change = fvk.address_at(
        1u32.wrapping_add(ordinal as u32),
        orchard::keys::Scope::Internal,
    );
    let change_address = UnifiedAddress::from_receivers(Some(change), None, None)
        .context("form change unified address")?
        .encode(&params);
    let target_height = synthetic_nu6_3_target_height(network)?;
    let mut notes = Vec::with_capacity(signature_count);
    for input in 0..signature_count {
        let address_index = (ordinal as u32)
            .saturating_mul(4)
            .saturating_add(input as u32);
        let address = fvk.address_at(address_index, orchard::keys::Scope::External);
        let mut note_rng = StdRng::from_seed(seed_bytes(0x31, ordinal, input));
        let version = orchard::bundle::BundleVersion::ironwood_v3();
        let mut note_builder = orchard::builder::Builder::new(
            orchard::builder::BundleType::DEFAULT,
            version,
            version.default_flags(),
            orchard::Anchor::empty_tree(),
        )
        .context("create synthetic note builder")?;
        note_builder.add_output(
            None,
            address,
            orchard::value::NoteValue::from_raw(INPUT_VALUE),
            Memo::Empty.encode().into_bytes(),
        )?;
        let (bundle, metadata) = note_builder
            .build::<i64>(&mut note_rng)?
            .context("synthetic funding bundle")?;
        let action = &bundle.actions()[metadata
            .output_action_index(0)
            .context("synthetic output index")?];
        let domain = orchard::note_encryption::IronwoodDomain::for_action(action);
        let (note, _, _) = try_note_decryption(
            &domain,
            &fvk.to_ivk(orchard::keys::Scope::External).prepare(),
            action,
        )
        .context("decrypt UFVK-owned synthetic note")?;
        notes.push(note);
    }
    let mut tree =
        ShardTree::<_, 32, 16>::new(MemoryShardStore::<MerkleHashOrchard, u32>::empty(), 100);
    let mut leaves = Vec::with_capacity(notes.len());
    for note in &notes {
        let cmx: orchard::note::ExtractedNoteCommitment = note.commitment().into();
        let leaf = MerkleHashOrchard::from_cmx(&cmx);
        tree.append(leaf, Retention::Marked)?;
        leaves.push(leaf);
    }
    tree.checkpoint(target_height - 1)?;
    let paths = leaves
        .iter()
        .enumerate()
        .map(|(index, leaf)| {
            let path = tree
                .witness_at_checkpoint_depth((index as u64).into(), 0)?
                .context("synthetic witness")?;
            Ok((path.root(*leaf).into(), path.into()))
        })
        .collect::<Result<Vec<(orchard::Anchor, orchard::tree::MerklePath)>>>()?;
    let anchor = paths[0].0;
    ensure!(
        paths.iter().all(|(candidate, _)| *candidate == anchor),
        "synthetic anchors disagree"
    );
    let mut builder = Builder::new(
        params,
        target_height.into(),
        BuildConfig::Standard {
            sapling_anchor: None,
            orchard_anchor: None,
            ironwood_anchor: Some(anchor),
            orchard_padding: BundlePadding::DEFAULT,
            ironwood_padding: BundlePadding::DEFAULT,
        },
    );
    for (note, (_, path)) in notes.into_iter().zip(paths) {
        builder
            .add_ironwood_spend::<zip317::FeeError>(fvk.clone(), note, path)
            .map_err(|error| anyhow::anyhow!("add UFVK-owned synthetic spend: {error:?}"))?;
    }
    let action_count = signature_count.max(2) as u64;
    let fee = action_count
        .checked_mul(MARGINAL_FEE)
        .context("synthetic fee overflow")?;
    let total_input = (signature_count as u64)
        .checked_mul(INPUT_VALUE)
        .context("synthetic input overflow")?;
    let change_value = total_input
        .checked_sub(PAYMENT_VALUE)
        .and_then(|value| value.checked_sub(fee))
        .context("synthetic change")?;
    builder
        .add_ironwood_output::<zip317::FeeError>(
            Some(fvk.to_ovk(orchard::keys::Scope::External)),
            recipient,
            Zatoshis::const_from_u64(if boundary_payment {
                PAYMENT_VALUE / 2
            } else {
                PAYMENT_VALUE
            }),
            MemoBytes::empty(),
        )
        .map_err(|error| anyhow::anyhow!("add synthetic payment: {error:?}"))?;
    if boundary_payment {
        builder
            .add_ironwood_output::<zip317::FeeError>(
                Some(fvk.to_ovk(orchard::keys::Scope::External)),
                second_recipient,
                Zatoshis::const_from_u64(PAYMENT_VALUE / 2),
                MemoBytes::empty(),
            )
            .map_err(|error| anyhow::anyhow!("add second synthetic payment: {error:?}"))?;
    }
    builder
        .add_ironwood_output::<zip317::FeeError>(
            Some(fvk.to_ovk(orchard::keys::Scope::Internal)),
            change,
            Zatoshis::const_from_u64(change_value),
            MemoBytes::empty(),
        )
        .map_err(|error| anyhow::anyhow!("add synthetic change: {error:?}"))?;
    let mut tx_rng = StdRng::from_seed(seed_bytes(0x71, ordinal, signature_count));
    let PcztResult {
        pczt_parts,
        ironwood_meta,
        ..
    } = builder
        .build_for_pczt(&mut tx_rng, &zip317::FeeRule::standard())
        .map_err(|error| anyhow::anyhow!("build UFVK measurement PCZT: {error:?}"))?;
    ensure!(
        pczt_parts.consensus_branch_id == BranchId::Nu6_3,
        "measurement branch changed"
    );
    let payment_index = ironwood_meta
        .output_action_index(0)
        .context("payment output index")?;
    let second_payment_index = boundary_payment
        .then(|| {
            ironwood_meta
                .output_action_index(1)
                .context("second payment output index")
        })
        .transpose()?;
    let change_index = ironwood_meta
        .output_action_index(if boundary_payment { 2 } else { 1 })
        .context("change output index")?;
    let created = Creator::build_from_parts(pczt_parts).context("create measurement PCZT")?;
    let pczt = IoFinalizer::new(created)
        .finalize_io()
        .map_err(|error| anyhow::anyhow!("finalize measurement PCZT: {error:?}"))?;
    let pczt = Updater::new(pczt)
        .update_ironwood_with(|mut updater| {
            updater.update_action_with(payment_index, |mut action| {
                action.set_output_user_address(recipient_address);
                Ok(())
            })?;
            if let (Some(second_payment_index), Some(second_recipient_address)) =
                (second_payment_index, second_recipient_address)
            {
                updater.update_action_with(second_payment_index, |mut action| {
                    action.set_output_user_address(second_recipient_address);
                    Ok(())
                })?;
            }
            updater.update_action_with(change_index, |mut action| {
                action.set_output_user_address(change_address);
                Ok(())
            })
        })
        .map_err(|error| anyhow::anyhow!("attach measurement recipient: {error:?}"))?
        .finish();
    let unsigned = pczt
        .ironwood()
        .actions()
        .iter()
        .filter(|action| action.spend().spend_auth_sig().is_none())
        .count();
    ensure!(
        unsigned == signature_count,
        "measurement required signature count changed"
    );
    let original = pczt
        .clone()
        .serialize()
        .map_err(|error| anyhow::anyhow!("serialize original PCZT: {error:?}"))?;
    let signer = zcash_client_backend::data_api::wallet::redact_pczt_for_signer(
        &pczt,
        zcash_client_backend::data_api::wallet::SignerView::Compact,
    )
    .serialize()
    .map_err(|error| anyhow::anyhow!("serialize signer PCZT: {error:?}"))?;
    let request = SigningRequest::new(
        request_id(ordinal, signature_count),
        network,
        pairing.base_account.account_commitment,
        signer.clone(),
    )?;
    let account = AccountContext::from_pairing_envelope(pairing)?;
    let validated = preflight_spend_v2(SpendPolicyV2::provisional(network), request.clone())?
        .validate(&account)?;
    ensure!(
        validated.required_signatures().len() == signature_count,
        "core required signature count changed"
    );
    ensure!(
        validated.effect_hash() == &effect_hash(&pczt)?,
        "core effect hash differs from original"
    );
    Ok(Member {
        original,
        signer,
        request,
        required_signatures: signature_count,
    })
}

fn request_frames(request: &SigningRoundRequest) -> Result<(Vec<String>, usize, usize)> {
    let mut encoder = UrFragmentEncoder::for_signing_round_request(request, FRAGMENT_DATA_BYTES)?;
    let source = encoder.fragment_count();
    ensure!(
        source <= MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS as usize,
        "request source-part limit"
    );
    let redundant = source.min(
        MAX_SIGNING_ROUND_REQUEST_UNIQUE_FRAGMENTS
            .checked_sub(source)
            .context("request source parts exceed unique-fragment limit")?,
    );
    let frames = (0..source + redundant)
        .map(|_| encoder.next_fragment().map_err(Into::into))
        .collect::<Result<Vec<_>>>()?;
    ensure!(
        frames.len() <= MAX_SIGNING_ROUND_REQUEST_INGEST_ATTEMPTS,
        "request attempt limit"
    );
    ensure!(
        frames.len() <= MAX_SIGNING_ROUND_REQUEST_UNIQUE_FRAGMENTS,
        "request unique-fragment limit"
    );
    ensure!(
        frames.len() <= MAX_SEQUENCE_NUMBER as usize,
        "request sequence limit"
    );
    ensure!(
        frames
            .iter()
            .all(|frame| frame.len() <= MAX_UR_FRAGMENT_BYTES),
        "request frame length limit"
    );
    ensure!(
        frames.iter().map(String::len).sum::<usize>()
            <= MAX_SIGNING_ROUND_REQUEST_CUMULATIVE_UR_BYTES,
        "request cumulative UR limit"
    );
    ensure!(
        frames
            .iter()
            .collect::<std::collections::HashSet<_>>()
            .len()
            == frames.len(),
        "finite request cycle contains duplicate UR text"
    );
    let mut reassembler = SigningRoundRequestReassembler::new();
    let mut completed = None;
    for (index, frame) in frames.iter().enumerate() {
        match reassembler.receive(frame, Duration::from_millis(index as u64))? {
            SigningRoundRequestReceiveStatus::Pending { .. }
            | SigningRoundRequestReceiveStatus::Duplicate { .. } => {}
            SigningRoundRequestReceiveStatus::Complete(value) => {
                completed = Some(*value);
                break;
            }
        }
    }
    ensure!(
        completed
            .context("finite request cycle did not reassemble")?
            .encode()?
            == request.encode()?,
        "finite request cycle reassembled different canonical bytes"
    );
    Ok((frames, source, redundant))
}

pub fn write_measurement(measurement: &GeneratedMeasurement, destination: &Path) -> Result<()> {
    create_private_directory(destination)?;
    let result = (|| {
        write_private(
            destination.join("account-pairing.cbor"),
            &Message::AccountPairingEnvelopeV1(Box::new(measurement.pairing.clone())).encode()?,
        )?;
        write_shape(destination, &measurement.target)?;
        write_shape(destination, &measurement.comparative)?;
        write_private(
            destination.join("measurement.json"),
            &serde_json::to_vec_pretty(&json!({
                "schema": "vizor.ufvk-signing-round-measurement.v1",
                "network": "mainnet",
                "syntheticNonbroadcastable": true,
                "containsSpendingMaterial": false,
                "fragmentDataBytes": FRAGMENT_DATA_BYTES,
                "target": measurement.target.metadata,
                "comparative": measurement.comparative.metadata,
                "verification": "verify_ufvk_round_measurement_response <measurement-dir> <target|comparative> <decoded-response-frames.json>"
            }))?,
        )?;
        Ok(())
    })();
    if result.is_err() {
        fs::remove_dir_all(destination).context("remove incomplete measurement output")?;
    }
    result
}

fn write_shape(root: &Path, shape: &GeneratedShape) -> Result<()> {
    let directory = root.join(&shape.metadata.name);
    create_private_directory(&directory)?;
    let originals = directory.join("originals");
    create_private_directory(&originals)?;
    write_private(directory.join("request.cbor"), &shape.request.encode()?)?;
    write_private(
        directory.join("request-frames.json"),
        &serde_json::to_vec_pretty(&shape.frames)?,
    )?;
    let mut metadata = Vec::with_capacity(shape.members.len());
    for (ordinal, member) in shape.members.iter().enumerate() {
        let relative = format!("originals/{ordinal:03}.pczt");
        write_private(directory.join(&relative), &member.original)?;
        metadata.push(OriginalMetadata {
            ordinal,
            path: relative,
            bytes: member.original.len(),
            signer_pczt_bytes: member.signer.len(),
            required_signatures: member.required_signatures,
        });
    }
    write_private(
        directory.join("originals.json"),
        &serde_json::to_vec_pretty(&metadata)?,
    )?;
    Ok(())
}

pub fn verify_response_capture(
    root: &Path,
    shape_name: &str,
    frames_path: &Path,
) -> Result<ShapeMetadata> {
    ensure!(
        matches!(shape_name, "target" | "comparative"),
        "shape must be target or comparative"
    );
    let pairing = read_pairing(root)?;
    let shape_root = root.join(shape_name);
    let request_bytes = read_bounded(&shape_root.join("request.cbor"), MAX_ENVELOPE_BYTES)?;
    let request = SigningRoundRequest::decode(&request_bytes)?;
    let originals_metadata: Vec<OriginalMetadata> = serde_json::from_slice(&read_bounded(
        &shape_root.join("originals.json"),
        64 * 1024,
    )?)?;
    ensure!(
        originals_metadata.len() == request.children().len(),
        "original metadata count mismatch"
    );
    let frames: Vec<String> = serde_json::from_slice(&read_bounded(frames_path, 512 * 1024)?)?;
    let response_bytes = reassemble_response(&frames)?;
    let context = TransparentOperationContext::from_pairing(&pairing)
        .map_err(|error| anyhow::anyhow!("pairing context: {error:?}"))?;
    let prepared = rounds::prepare_round_zero(
        &context,
        SpendPolicyV2::provisional(pairing.base_account.network),
        request.clone(),
        limits(),
    )
    .map_err(|error| anyhow::anyhow!("core request admission: {error:?}"))?;
    let verified = prepared
        .verify_response(&response_bytes)
        .map_err(|error| anyhow::anyhow!("response verification: {error:?}"))?;
    let response = verified.response();
    ensure!(
        response.children().len() == request.children().len(),
        "response item count mismatch"
    );
    for (index, ((request_child, response_child), original_metadata)) in request
        .children()
        .iter()
        .zip(response.children())
        .zip(&originals_metadata)
        .enumerate()
    {
        ensure!(
            request_child.global_ordinal() == index as u32
                && response_child.global_ordinal() == index as u32
                && original_metadata.ordinal == index,
            "response/original order mismatch"
        );
        ensure!(
            response_child.response().signatures.len() == original_metadata.required_signatures,
            "response signature count mismatch"
        );
        ensure!(
            Path::new(&original_metadata.path)
                .components()
                .all(|component| matches!(component, Component::Normal(_))),
            "original path is not a plain relative path"
        );
        let original_path = shape_root.join(&original_metadata.path);
        ensure!(
            original_path.starts_with(&shape_root),
            "original path escapes shape directory"
        );
        let original = read_bounded(&original_path, MAX_PCZT_BYTES)?;
        verify_original_application(
            &original,
            request_child.request(),
            response_child.response(),
        )?;
    }
    let measurement: serde_json::Value =
        serde_json::from_slice(&read_bounded(&root.join("measurement.json"), 64 * 1024)?)?;
    let metadata: ShapeMetadata = serde_json::from_value(measurement[shape_name].clone())?;
    ensure!(
        metadata.actual_signatures
            == response
                .children()
                .iter()
                .map(|child| child.response().signatures.len())
                .sum::<usize>(),
        "metadata signature count mismatch"
    );
    Ok(metadata)
}

fn verify_original_application(
    original_bytes: &[u8],
    request: &SigningRequest,
    response: &SigningResponse,
) -> Result<()> {
    let original = Pczt::parse(original_bytes)
        .map_err(|error| anyhow::anyhow!("parse original PCZT: {error:?}"))?;
    let before = effect_hash(&original)?;
    let signer_view = zcash_client_backend::data_api::wallet::redact_pczt_for_signer(
        &original,
        zcash_client_backend::data_api::wallet::SignerView::Compact,
    )
    .serialize()
    .map_err(|error| anyhow::anyhow!("serialize original signer view: {error:?}"))?;
    ensure!(
        signer_view == request.pczt(),
        "original PCZT does not match request signer view"
    );
    let mut signer = Signer::new(original)
        .map_err(|error| anyhow::anyhow!("open original signer: {error:?}"))?;
    for signature in &response.signatures {
        ensure!(
            signature.pool == PoolId::Ironwood,
            "response contains unsupported signature pool"
        );
        signer
            .apply_orchard_spend_auth_signature(&SpendAuthSignature::from_parts(
                orchard::ValuePool::Ironwood,
                signature.action_index as usize,
                signature.signature,
            ))
            .map_err(|error| anyhow::anyhow!("apply response signature: {error:?}"))?;
    }
    let signed = signer.finish();
    ensure!(
        effect_hash(&signed)? == before,
        "signature application changed transaction effects"
    );
    Ok(())
}

fn reassemble_response(frames: &[String]) -> Result<Vec<u8>> {
    ensure!(!frames.is_empty(), "decoded response frames are empty");
    let mut reassembler = SigningRoundResponseReassembler::new();
    for (index, frame) in frames.iter().enumerate() {
        match reassembler.receive(frame, Duration::from_millis(index as u64))? {
            SigningRoundResponseReceiveStatus::Pending { .. } => {}
            SigningRoundResponseReceiveStatus::Duplicate { .. } => {
                bail!("decoded response frames contain a duplicate")
            }
            SigningRoundResponseReceiveStatus::Complete(response) => {
                ensure!(
                    index + 1 == frames.len(),
                    "response completed before final frame"
                );
                return Ok(response.encode()?);
            }
        }
    }
    bail!("decoded response frames did not complete")
}

#[cfg(test)]
fn build_signed_test_response(
    shape: &GeneratedShape,
    pairing: &AccountPairingEnvelopeV1,
    seed: &[u8],
) -> Result<SigningRoundResponse> {
    let context = TransparentOperationContext::from_pairing(pairing)
        .map_err(|error| anyhow::anyhow!("pairing context: {error:?}"))?;
    let prepared = rounds::prepare_round_zero(
        &context,
        SpendPolicyV2::provisional(pairing.base_account.network),
        shape.request.clone(),
        limits(),
    )
    .map_err(|error| anyhow::anyhow!("prepare test response: {error:?}"))?;
    let aggregate = vault_protocol::ReviewHash::new(*prepared.review().binding().as_bytes());
    let prefix = AcceptedPrefixDigest::new(prepared.projected_prefix_digest());
    let review_hashes = prepared.member_review_hashes().collect::<Vec<_>>();
    let required = prepared
        .member_reviews()
        .map(|(ordinal, review)| {
            let payment = review.payment().context("test response payment review")?;
            let locations = payment
                .required_signatures
                .iter()
                .map(|location| {
                    ensure!(
                        location.pool == ReviewPoolV2::Ironwood,
                        "test response requires a non-Ironwood signature"
                    );
                    Ok(location.action_index)
                })
                .collect::<Result<Vec<_>>>()?;
            Ok((ordinal, locations))
        })
        .collect::<Result<Vec<_>>>()?;
    let params = network_params(pairing.base_account.network);
    let sk = orchard::keys::SpendingKey::from_zip32_seed(
        seed,
        params.network_type().coin_type(),
        zip32::AccountId::try_from(pairing.base_account.account_index)
            .map_err(|_| anyhow::anyhow!("test response account index"))?,
    )
    .map_err(|_| anyhow::anyhow!("derive public test signer"))?;
    let ask = orchard::keys::SpendAuthorizingKey::from(&sk);
    let mut children = Vec::with_capacity(shape.members.len());
    for (ordinal, member) in shape.members.iter().enumerate() {
        ensure!(
            review_hashes[ordinal].0 == ordinal as u32 && required[ordinal].0 == ordinal as u32,
            "test response review order"
        );
        let mut pczt = Pczt::parse(member.request.pczt())
            .map_err(|error| anyhow::anyhow!("parse test signer PCZT: {error:?}"))?;
        pczt.resolve_fields()
            .map_err(|error| anyhow::anyhow!("resolve test signer PCZT: {error:?}"))?;
        let mut signer = Signer::new(pczt)
            .map_err(|error| anyhow::anyhow!("open test signer PCZT: {error:?}"))?;
        for action_index in &required[ordinal].1 {
            signer
                .sign_ironwood(*action_index as usize, &ask)
                .map_err(|error| anyhow::anyhow!("sign public test action: {error:?}"))?;
        }
        let signed = signer.finish();
        let signatures = required[ordinal]
            .1
            .iter()
            .map(|action_index| {
                let signature = signed
                    .ironwood()
                    .actions()
                    .get(*action_index as usize)
                    .and_then(|action| *action.spend().spend_auth_sig())
                    .context("public test signature")?;
                Ok(ActionSignature {
                    pool: PoolId::Ironwood,
                    action_index: *action_index,
                    signature,
                })
            })
            .collect::<Result<Vec<_>>>()?;
        let response = SigningResponse::new(
            member.request.request_id,
            member.request.account_commitment,
            member.request.request_digest,
            review_hashes[ordinal].1,
            signatures,
        )?;
        children.push(SigningRoundResponseItem::new(ordinal as u32, response));
    }
    Ok(SigningRoundResponse::new(
        &shape.request,
        aggregate,
        prefix,
        children,
    )?)
}

fn read_pairing(root: &Path) -> Result<AccountPairingEnvelopeV1> {
    let bytes = read_bounded(&root.join("account-pairing.cbor"), 16 * 1024)?;
    let Message::AccountPairingEnvelopeV1(pairing) = Message::decode(&bytes)? else {
        bail!("measurement pairing file has wrong message kind")
    };
    ensure!(
        Message::AccountPairingEnvelopeV1(pairing.clone()).encode()? == bytes,
        "measurement pairing is not canonical"
    );
    Ok(*pairing)
}

fn effect_hash(pczt: &Pczt) -> Result<[u8; 32]> {
    Ok(*txid_from_io_finalized_pczt(pczt.clone())?.as_ref())
}

fn network_params(network: NetworkId) -> Network {
    match network {
        NetworkId::Mainnet => Network::MainNetwork,
        NetworkId::Testnet => Network::TestNetwork,
    }
}

fn seed_bytes(domain: u8, ordinal: usize, inner: usize) -> [u8; 32] {
    let mut bytes = [domain; 32];
    bytes[1..9].copy_from_slice(&(ordinal as u64).to_be_bytes());
    bytes[9..17].copy_from_slice(&(inner as u64).to_be_bytes());
    bytes
}

fn request_id(ordinal: usize, signatures: usize) -> RequestId {
    RequestId::new(seed_bytes(0x51, ordinal, signatures))
}

fn operation_id(name: &str) -> LogicalOperationId {
    let mut bytes = [0x4f; 32];
    bytes[0] = if name == "target" { 0x54 } else { 0x43 };
    LogicalOperationId::new(bytes)
}

fn limits() -> SigningRoundLimits {
    SigningRoundLimits::new(
        MAX_SIGNING_ROUND_MEMBERS,
        4096,
        MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES,
        8 * 1024 * 1024,
        8 * 1024 * 1024,
        MAX_SIGNING_ROUND_MEMBERS,
    )
    .expect("nonzero protocol limits")
}

fn read_bounded(path: &Path, max: usize) -> Result<Vec<u8>> {
    let metadata = fs::symlink_metadata(path)?;
    ensure!(
        metadata.file_type().is_file(),
        "input must be a regular file"
    );
    ensure!(metadata.len() <= max as u64, "input file is too large");
    let mut bytes = Vec::with_capacity(metadata.len() as usize);
    File::open(path)?
        .take(max as u64 + 1)
        .read_to_end(&mut bytes)?;
    ensure!(bytes.len() <= max, "input file is too large");
    Ok(bytes)
}

fn create_private_directory(path: &Path) -> Result<()> {
    fs::create_dir(path).with_context(|| format!("create private directory {}", path.display()))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(path, fs::Permissions::from_mode(0o700))?;
    }
    Ok(())
}

fn write_private(path: PathBuf, bytes: &[u8]) -> Result<()> {
    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options.open(&path)?;
    file.write_all(bytes)?;
    file.sync_all()?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::{fs, os::unix::fs::PermissionsExt};

    use vault_protocol::{
        Message, UrFragmentEncoder,
        signing_round::{SigningRoundResponse, SigningRoundResponseItem},
    };

    use super::*;
    use crate::fixture::SYNTHETIC_VAULT_SEED;

    fn public_mainnet_pairing() -> AccountPairingEnvelopeV1 {
        let bytes = include_bytes!(
            "../../vault-core/tests/fixtures/signing-round-v1/mainnet/base-ordinary-ironwood/account-pairing.cbor"
        );
        let Message::AccountPairingEnvelopeV1(pairing) = Message::decode(bytes).unwrap() else {
            panic!("public pairing kind")
        };
        *pairing
    }

    fn response_frames(response: &SigningRoundResponse) -> Vec<String> {
        let mut encoder = UrFragmentEncoder::for_signing_round_response(response, 400).unwrap();
        (0..encoder.fragment_count())
            .map(|_| encoder.next_fragment().unwrap())
            .collect()
    }

    #[test]
    fn source_part_round_uses_the_public_testnet_reference_pairing_and_payment_oracle() {
        let source = public_testnet_source_part_round().unwrap();
        assert_eq!(source.pairing.base_account.network, NetworkId::Testnet);
        assert_eq!(source.pairing.base_account.account_index, 0);
        assert_eq!(
            hex::encode(source.pairing.base_account.account_commitment.as_bytes()),
            "cb511050305b1cb9ba3d007b9d93ef67e248f086aa476412a4d8fcf3a4dace80"
        );
        assert_eq!(source.member_count, 39);
        assert_eq!(source.required_signatures, 94);
        let oracle = source.review_oracle.as_object().unwrap();
        assert_eq!(oracle["schema"], "seal.signing-round-review-oracle.v1");
        assert_eq!(oracle["profile"], "signing_round_v1");
        assert_eq!(oracle["purpose"], "payment");
        assert_eq!(oracle["roundIndex"], 0);
        assert_eq!(oracle["roundCount"], 1);
        assert_eq!(oracle["firstOrdinal"], 0);
        assert_eq!(oracle["endOrdinal"], 39);
        let members = oracle["members"].as_array().unwrap();
        assert_eq!(members.len(), 39);
        assert_eq!(
            members
                .iter()
                .map(|member| member["requiredSignatures"].as_array().unwrap().len())
                .sum::<usize>(),
            94
        );
        assert!(members.iter().all(|member| {
            member["network"] == "testnet"
                && member["accountCommitment"]
                    == "cb511050305b1cb9ba3d007b9d93ef67e248f086aa476412a4d8fcf3a4dace80"
                && member["requiredSignatures"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .all(|signature| signature["pool"] == "ironwood")
        }));

        let counts = (0..TARGET_MEMBERS)
            .map(|index| if index < 16 { 3 } else { 2 })
            .collect::<Vec<_>>();
        let exact = build_shape(
            &source.pairing,
            "source-part-exact",
            TARGET_MEMBERS,
            counts,
            TARGET_MEMBERS,
            TARGET_SIGNATURES,
            None,
        );
        let error = match exact {
            Ok(_) => panic!("40/96 Testnet shape unexpectedly fit the envelope"),
            Err(error) => error,
        };
        assert!(
            format!("{error:#}").contains("EnvelopeTooLarge(71881)"),
            "unexpected 40/96 obstruction: {error:#}"
        );
    }

    #[test]
    fn exact_shapes_use_ufvk_only_and_verify_actual_signatures() {
        let pairing = public_mainnet_pairing();
        let generated = generate(pairing.clone()).unwrap();
        assert_eq!(generated.target.metadata.actual_members, 40);
        assert_eq!(generated.target.metadata.actual_signatures, 96);
        assert!(generated.target.metadata.exact_requested_shape);
        assert!(generated.target.metadata.combined_pczt_bytes <= MAX_PCZT_BYTES);
        assert!(generated.target.metadata.request_bytes <= MAX_ENVELOPE_BYTES);
        assert_eq!(
            generated.target.metadata.response_projected_primary_frames,
            32
        );
        assert_eq!(generated.comparative.metadata.actual_members, 8);
        assert_eq!(generated.comparative.metadata.actual_signatures, 24);

        let temp = tempfile::tempdir().unwrap();
        let measurement = temp.path().join("measurement");
        write_measurement(&generated, &measurement).unwrap();
        let frames_path = temp.path().join("response-frames.json");
        for (name, shape, signatures) in [
            ("target", &generated.target, 96),
            ("comparative", &generated.comparative, 24),
        ] {
            let response =
                build_signed_test_response(shape, &pairing, &SYNTHETIC_VAULT_SEED).unwrap();
            fs::write(
                &frames_path,
                serde_json::to_vec(&response_frames(&response)).unwrap(),
            )
            .unwrap();
            let receipt = verify_response_capture(&measurement, name, &frames_path).unwrap();
            assert_eq!(receipt.actual_signatures, signatures);
        }

        let response =
            build_signed_test_response(&generated.comparative, &pairing, &SYNTHETIC_VAULT_SEED)
                .unwrap();

        let wrong_children = response
            .children()
            .iter()
            .enumerate()
            .map(|(index, child)| {
                let mut response = child.response().clone();
                if index == 0 {
                    response.signatures[0].signature[0] ^= 1;
                }
                SigningRoundResponseItem::new(child.global_ordinal(), response)
            })
            .collect::<Vec<_>>();
        let wrong = SigningRoundResponse::new(
            &generated.comparative.request,
            response.aggregate_review_hash(),
            response.accepted_prefix_digest(),
            wrong_children,
        )
        .unwrap();
        fs::write(
            &frames_path,
            serde_json::to_vec(&response_frames(&wrong)).unwrap(),
        )
        .unwrap();
        assert!(verify_response_capture(&measurement, "comparative", &frames_path).is_err());

        let mut reordered = response
            .children()
            .iter()
            .map(|child| {
                SigningRoundResponseItem::new(child.global_ordinal(), child.response().clone())
            })
            .collect::<Vec<_>>();
        reordered.swap(0, 1);
        assert!(
            SigningRoundResponse::new(
                &generated.comparative.request,
                response.aggregate_review_hash(),
                response.accepted_prefix_digest(),
                reordered,
            )
            .is_err()
        );
        let missing = response
            .children()
            .iter()
            .take(response.children().len() - 1)
            .map(|child| {
                SigningRoundResponseItem::new(child.global_ordinal(), child.response().clone())
            })
            .collect();
        assert!(
            SigningRoundResponse::new(
                &generated.comparative.request,
                response.aggregate_review_hash(),
                response.accepted_prefix_digest(),
                missing,
            )
            .is_err()
        );
    }

    #[test]
    fn private_account_input_rejects_network_permissions_and_corruption() {
        let pairing = public_mainnet_pairing();
        let bytes = Message::AccountPairingEnvelopeV1(Box::new(pairing))
            .encode()
            .unwrap();
        let temp = tempfile::tempdir().unwrap();
        let path = temp.path().join("pairing.cbor");
        fs::write(&path, &bytes).unwrap();
        fs::set_permissions(&path, fs::Permissions::from_mode(0o600)).unwrap();
        assert!(read_private_pairing(&path, NetworkId::Mainnet).is_ok());
        assert!(read_private_pairing(&path, NetworkId::Testnet).is_err());

        let raw_path = temp.path().join("account.ufvk");
        fs::write(
            &raw_path,
            public_mainnet_pairing().base_account.canonical_ufvk,
        )
        .unwrap();
        fs::set_permissions(&raw_path, fs::Permissions::from_mode(0o600)).unwrap();
        let raw = read_private_pairing(&raw_path, NetworkId::Mainnet).unwrap();
        assert_eq!(
            raw.base_account.account_commitment,
            public_mainnet_pairing().base_account.account_commitment
        );
        assert_eq!(raw.base_account.account_index, 0);

        fs::set_permissions(&path, fs::Permissions::from_mode(0o644)).unwrap();
        assert!(read_private_pairing(&path, NetworkId::Mainnet).is_err());
        fs::set_permissions(&path, fs::Permissions::from_mode(0o600)).unwrap();
        let mut corrupted = bytes;
        let last = corrupted.len() - 1;
        corrupted[last] ^= 1;
        fs::write(&path, corrupted).unwrap();
        assert!(read_private_pairing(&path, NetworkId::Mainnet).is_err());
    }
}
