//! Measures retained producer PCZTs without estimating the future D10 wire format.

use std::{
    collections::{BTreeMap, BTreeSet},
    env,
    fs::{self, File, OpenOptions},
    io::{Read, Write},
    path::{Component, Path, PathBuf},
};

use anyhow::{Context, Result, ensure};
use pczt::Pczt;
use qrcode::{EcLevel, QrCode};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use vault_core::{
    AccountContext,
    spend_v2::{
        OutputRoleV2, ReviewPoolV2, SpendPolicyV2, SpendScopeV2, ValidatedSpendV2,
        validate_spend_v2,
    },
};
use vault_protocol::{
    ActionSignature, DEFAULT_FRAGMENT_DATA_BYTES, MAX_ENVELOPE_BYTES, MAX_PCZT_BYTES, Message,
    PoolId, ReviewHash, SigningResponse, UrFragmentEncoder,
    logical_manifest::{
        LogicalManifestChild, LogicalManifestEdge, LogicalManifestRound, LogicalOperationId,
        LogicalSigningManifest,
    },
    signing_round::{
        AcceptedPrefixDigest, SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse,
        SigningRoundResponseItem,
    },
};

const INDEX_SCHEMA: &str = "vizor.producer-approved-schedule.index.v1";
const MAX_INDEX_BYTES: usize = 64 * 1024;
const MAX_MANIFEST_BYTES: usize = 256 * 1024;
const MAX_INPUT_BYTES: usize = 128 * 1024;
const COMPANION_FRAGMENT_DATA_BYTES: usize = 200;
const COMPANION_FRAME_INTERVAL_MS: usize = 200;
const VAULT_RESPONSE_FRAGMENT_DATA_BYTES: usize = 400;
const MAX_COMPANION_REQUEST_FRAMES: usize = 128;
const MAX_VAULT_RESPONSE_FRAMES: usize = 12;
const MAX_VAULT_QR_MODULES: usize = 117;
const NATIVE_RESPONSE_CARRIER_BYTES: usize = 192 * 1024;
const EXPECTED_FIXTURES: [(&str, usize); 4] = [
    ("direct-canonical", 1),
    ("consolidation", 3),
    ("fanout", 15),
    ("multi-stage", 61),
];

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Index {
    schema: String,
    source: Value,
    fixtures: Vec<IndexFixture>,
    account_export_derivation: Value,
}

impl Index {
    fn validate_current_derivation(&self) -> Result<()> {
        ensure!(
            self.account_export_derivation
                == json!({
                    "account_export": "derived by the current Vault canonical Orchard-plus-Sapling-plus-P2PKH account export",
                    "authority": "public raw 32-byte zero seed",
                    "producer_artifacts": "retained from the original producer source"
                }),
            "unexpected current account export derivation"
        );
        Ok(())
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct IndexFixture {
    fixture: String,
    manifest: FileDescriptor,
}

#[derive(Clone, Deserialize)]
#[serde(deny_unknown_fields)]
struct FileDescriptor {
    path: String,
    bytes: usize,
    sha256: String,
}

#[derive(Deserialize)]
struct Manifest {
    schema: String,
    fixture: String,
    source: Value,
    network: String,
    account_index: u32,
    public_seed_hex: String,
    base_account_ufvk: String,
    canonical_watch_ufvk: String,
    account_export: FileDescriptor,
    node_count: usize,
    nodes: Vec<Node>,
}

#[derive(Deserialize)]
struct Node {
    local_pczt_index: usize,
    role: String,
    original: FileDescriptor,
    compact: FileDescriptor,
    resolved: FileDescriptor,
    single_request: FileDescriptor,
    single_review_diagnostic: ReviewDiagnostic,
}

#[derive(Deserialize)]
struct ReviewDiagnostic {
    required_signatures: Vec<SignatureLocation>,
}

#[derive(Clone, Debug, Deserialize, Eq, Ord, PartialEq, PartialOrd, Serialize)]
struct SignatureLocation {
    pool: String,
    action_index: usize,
}

#[derive(Clone, Copy)]
struct Counts {
    transparent_inputs: usize,
    transparent_outputs: usize,
    sapling_spends: usize,
    sapling_outputs: usize,
    orchard_actions: usize,
    ironwood_actions: usize,
}

#[derive(Debug)]
enum InputMode {
    FixtureRoot(PathBuf),
    UnifiedRounds(PathBuf),
    Request(PathBuf, vault_protocol::UrMessageType),
}

fn main() -> Result<()> {
    let (input, output) = parse_args()?;
    let report = match input {
        InputMode::FixtureRoot(fixture_root) => inspect_root(&fixture_root)?,
        InputMode::UnifiedRounds(fixture_root) => inspect_unified_rounds(&fixture_root)?,
        InputMode::Request(request, ur_type) => inspect_request_file(&request, ur_type)?,
    };
    let bytes = serde_json::to_vec_pretty(&report)?;
    if let Some(path) = output {
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&path)
            .with_context(|| format!("create output {}", path.display()))?;
        file.write_all(&bytes)?;
        file.write_all(b"\n")?;
    } else {
        std::io::stdout().write_all(&bytes)?;
        std::io::stdout().write_all(b"\n")?;
    }
    Ok(())
}

fn parse_args() -> Result<(InputMode, Option<PathBuf>)> {
    parse_args_from(env::args().skip(1))
}

fn parse_args_from(args: impl IntoIterator<Item = String>) -> Result<(InputMode, Option<PathBuf>)> {
    let mut fixture_root = None;
    let mut request = None;
    let mut request_ur_type = None;
    let mut unified_rounds = false;
    let mut output = None;
    let mut args = args.into_iter();
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--fixture-root" => {
                ensure!(fixture_root.is_none(), "duplicate --fixture-root");
                fixture_root = Some(PathBuf::from(
                    args.next().context("--fixture-root requires a path")?,
                ));
            }
            "--output" => {
                ensure!(output.is_none(), "duplicate --output");
                output = Some(PathBuf::from(
                    args.next().context("--output requires a path")?,
                ));
            }
            "--request" => {
                ensure!(request.is_none(), "duplicate --request");
                request = Some(PathBuf::from(
                    args.next().context("--request requires a path")?,
                ));
            }
            "--request-ur-type" => {
                ensure!(request_ur_type.is_none(), "duplicate --request-ur-type");
                let value = args.next().context("--request-ur-type requires a value")?;
                let parsed = vault_protocol::UrMessageType::from_ur_type(&value);
                ensure!(parsed.is_request(), "unsupported request UR type {value:?}");
                request_ur_type = Some(parsed);
            }
            "--unified-rounds" => {
                ensure!(!unified_rounds, "duplicate --unified-rounds");
                unified_rounds = true;
            }
            _ => anyhow::bail!("unknown argument {arg:?}"),
        }
    }
    ensure!(
        fixture_root.is_none() || request.is_none(),
        "--fixture-root and --request are mutually exclusive"
    );
    ensure!(
        !unified_rounds || request.is_none(),
        "--unified-rounds and --request are mutually exclusive"
    );
    let default_root =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/approved-schedule-producer");
    let input = match request {
        Some(request) => InputMode::Request(
            request,
            request_ur_type.context("--request requires --request-ur-type")?,
        ),
        None if request_ur_type.is_some() => {
            anyhow::bail!("--request-ur-type requires --request")
        }
        None if unified_rounds => InputMode::UnifiedRounds(fixture_root.unwrap_or(default_root)),
        None => InputMode::FixtureRoot(fixture_root.unwrap_or(default_root)),
    };
    Ok((input, output))
}

fn inspect_request_file(path: &Path, ur_type: vault_protocol::UrMessageType) -> Result<Value> {
    let request_bytes = read_bounded_regular(path, MAX_INPUT_BYTES, "request")?;
    ensure!(ur_type.is_request(), "expected a request UR type");
    let message = Message::decode_for_ur_type(ur_type.as_str(), &request_bytes)
        .context("decode current vault-protocol request")?;
    let kind = request_kind(&message).context("message is not a current request")?;
    ensure!(
        message.encode()? == request_bytes,
        "request is not canonical"
    );
    Ok(json!({
        "schema": "vault.existing-request-resource-measurement.v1",
        "scope": "one existing vault-protocol request",
        "input": {
            "path": path.display().to_string(),
            "bytes": request_bytes.len(),
            "sha256": sha256_hex(&request_bytes),
            "urType": ur_type.as_str(),
            "messageFamily": kind,
        },
        "transport": {
            "companion200BytePrimaryCycle": transport_report(
                &message,
                COMPANION_FRAGMENT_DATA_BYTES,
                Some(COMPANION_FRAME_INTERVAL_MS),
            ),
            "vaultProtocolDefaultPrimaryCycle": transport_report(
                &message,
                DEFAULT_FRAGMENT_DATA_BYTES,
                None,
            ),
            "opticalTimingClaim": false,
        },
        "futureD10": "not_supported",
    }))
}

fn request_kind(message: &Message) -> Option<&'static str> {
    match message {
        Message::SigningRequest(_) => Some("signing-request"),
        Message::SigningRoundRequest(_) => Some("signing-round-request"),
        Message::IndependentBatchRequest(_) => Some("independent-batch-request"),
        Message::AccountExport(_)
        | Message::SigningResponse(_)
        | Message::SigningRoundResponse(_)
        | Message::IndependentBatchResponse(_) => None,
    }
}

struct UnifiedNode {
    request: vault_protocol::SigningRequest,
    validated: ValidatedSpendV2,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
struct MeasuredEdge {
    parent_ordinal: u32,
    pool: PoolId,
    parent_output_index: u32,
    child_ordinal: u32,
    child_input_index: u32,
}

struct RoundGeometry {
    request_bytes: usize,
    request_sha256: String,
    request_frames: usize,
    request_max_modules: usize,
    response_bytes: usize,
    response_sha256: String,
    response_frames: usize,
    response_max_modules: usize,
    pczt_bytes: usize,
    total_actions: usize,
    required_signatures: usize,
    sum_of_member_review_cbor_bytes: usize,
    fit: bool,
    failures: Vec<&'static str>,
}

fn inspect_unified_rounds(root: &Path) -> Result<Value> {
    let root = root
        .canonicalize()
        .with_context(|| format!("canonicalize fixture root {}", root.display()))?;
    ensure!(root.is_dir(), "fixture root is not a directory");
    let index_path = root.join("INDEX.json");
    let index_bytes = read_bounded_regular(&index_path, MAX_INDEX_BYTES, "INDEX")?;
    let index: Index = serde_json::from_slice(&index_bytes).context("parse INDEX")?;
    index.validate_current_derivation()?;
    ensure!(index.schema == INDEX_SCHEMA, "unexpected INDEX schema");
    ensure!(
        index.fixtures.len() == EXPECTED_FIXTURES.len(),
        "unexpected fixture count"
    );
    let actual_names = index
        .fixtures
        .iter()
        .map(|fixture| fixture.fixture.as_str())
        .collect::<BTreeSet<_>>();
    let expected_names = EXPECTED_FIXTURES
        .iter()
        .map(|(name, _)| *name)
        .collect::<BTreeSet<_>>();
    ensure!(
        actual_names.len() == index.fixtures.len() && actual_names == expected_names,
        "unexpected or duplicate fixture set"
    );

    let expected_counts = EXPECTED_FIXTURES.into_iter().collect::<BTreeMap<_, _>>();
    let mut fixture_reports = Vec::with_capacity(index.fixtures.len());
    for fixture in &index.fixtures {
        let fixture_root = checked_join(&root, Path::new(&fixture.fixture))?;
        let manifest_path = checked_join(&fixture_root, Path::new(&fixture.manifest.path))?;
        let manifest_bytes = verify_descriptor(
            &manifest_path,
            &fixture.manifest,
            MAX_MANIFEST_BYTES,
            "manifest",
        )?;
        let manifest: Manifest = serde_json::from_slice(&manifest_bytes)
            .with_context(|| format!("parse {} manifest", fixture.fixture))?;
        ensure!(
            manifest.fixture == fixture.fixture,
            "manifest fixture mismatch"
        );
        ensure!(manifest.source == index.source, "manifest source mismatch");
        ensure!(
            manifest.node_count == expected_counts[fixture.fixture.as_str()]
                && manifest.nodes.len() == manifest.node_count,
            "manifest node count mismatch"
        );
        ensure!(
            manifest
                .nodes
                .iter()
                .enumerate()
                .all(|(index, node)| node.local_pczt_index == index),
            "node indices are not ordered and contiguous"
        );
        fixture_reports.push(inspect_unified_fixture(
            &fixture_root,
            &manifest,
            &fixture.manifest,
        )?);
    }

    Ok(json!({
        "schema": "vault.d10-unified-round-geometry-measurement.v1",
        "scope": "test-only shielded-only structural measurement of semantic account export, compact PCZTs and canonical single requests; original and resolved PCZTs are outside this mode",
        "source": index.source,
        "index": {
            "path": "INDEX.json",
            "bytes": index_bytes.len(),
            "sha256": sha256_hex(&index_bytes),
        },
        "candidatePartition": {
            "authority": false,
            "algorithm": "start with singleton rounds; greedily merge adjacent rounds only when every resulting real codec request and structural placeholder response remains within the measured limits",
            "neverSplitsTransaction": true,
            "shippingPartitionPlanner": false,
        },
        "limitsObserved": {
            "perRoundPcztBytes": MAX_PCZT_BYTES,
            "perRoundEnvelopeBytes": MAX_ENVELOPE_BYTES,
            "requestFragmentDataBytes": COMPANION_FRAGMENT_DATA_BYTES,
            "requestMaxPrimaryFrames": MAX_COMPANION_REQUEST_FRAMES,
            "responseFragmentDataBytes": VAULT_RESPONSE_FRAGMENT_DATA_BYTES,
            "responseMaxPrimaryFrames": MAX_VAULT_RESPONSE_FRAMES,
            "responseMaxQrModules": MAX_VAULT_QR_MODULES,
            "nativeResponseCarrierBytes": NATIVE_RESPONSE_CARRIER_BYTES,
        },
        "responseEvidence": {
            "cryptographicallyValid": false,
            "signatureBytes": "fixed 64-byte non-valid placeholders at exact native-validated locations",
            "aggregateReviewHash": "structural placeholder",
            "acceptedPrefixDigest": "structural placeholder",
            "mobileRenderAcceptance": "not_implemented",
            "companionReceiverAcceptance": "not_implemented",
            "nativePrefixLayoutAndCapacity": "not_implemented",
            "nativeAggregateApproval": "not_implemented",
            "nativeCarrierAcceptance": "not_implemented; 192 KiB describes the rendered matrix carrier, not a CBOR admission bound",
            "aggregateReviewBytes": "not_implemented; reported member review bytes are not an aggregate review encoding",
            "cameraOrOpticalClaim": false,
        },
        "fixtures": fixture_reports,
    }))
}

fn inspect_unified_fixture(
    root: &Path,
    manifest: &Manifest,
    manifest_descriptor: &FileDescriptor,
) -> Result<Value> {
    let account_bytes = verify_relative(root, &manifest.account_export, "account export")?;
    let account_message = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::Account.as_str(),
        &account_bytes,
    )
    .context("decode account export")?;
    ensure!(
        account_message.encode()? == account_bytes,
        "non-canonical account export"
    );
    let Message::AccountExport(account_export) = account_message else {
        anyhow::bail!("account export has the wrong message family")
    };
    ensure!(
        manifest.public_seed_hex == "00".repeat(32),
        "unexpected public raw-seed authority"
    );
    ensure!(
        manifest.network
            == match account_export.network {
                vault_protocol::NetworkId::Mainnet => "mainnet",
                vault_protocol::NetworkId::Testnet => "testnet",
            }
            && manifest.account_index == account_export.account_index
            && manifest.base_account_ufvk == account_export.canonical_ufvk,
        "retained account provenance differs from manifest"
    );
    let current_account_export = vault_protocol::AccountExport::new(
        account_export.network,
        account_export.account_index,
        account_export.seed_fingerprint,
        manifest.canonical_watch_ufvk.clone(),
    )
    .context("construct current public account export")?;
    let account = AccountContext::from_account_export(&current_account_export)
        .context("derive current account context from retained public authority")?;
    let derived = AccountContext::from_synthetic_seed(account_export.network, &[0; 32])
        .context("derive independently asserted public raw-seed account")?;
    ensure!(
        derived.account_commitment() == current_account_export.account_commitment
            && account.account_commitment() == derived.account_commitment(),
        "current account export differs from the asserted public raw-zero seed"
    );

    let mut nodes = Vec::with_capacity(manifest.nodes.len());
    for node in &manifest.nodes {
        let request_bytes = verify_relative(root, &node.single_request, "single request")?;
        let message = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::SignRequest.as_str(),
            &request_bytes,
        )
        .context("decode retained single request")?;
        ensure!(
            message.encode()? == request_bytes,
            "non-canonical single request"
        );
        let Message::SigningRequest(request) = message else {
            anyhow::bail!("retained single request has the wrong message kind")
        };
        let compact = verify_relative(root, &node.compact, "compact PCZT")?;
        ensure!(
            request.pczt() == compact,
            "request PCZT differs from compact descriptor"
        );
        let current_request = vault_protocol::SigningRequest::new(
            request.request_id,
            request.network,
            current_account_export.account_commitment,
            request.pczt().to_vec(),
        )
        .context("bind retained PCZT to current public account")?;
        let validated = validate_spend_v2(
            SpendPolicyV2::provisional(current_request.network),
            &current_request,
            &account,
            SpendScopeV2::Single,
        )
        .with_context(|| format!("validate retained node {}", node.local_pczt_index))?;
        ensure!(
            validated.verified_facts().transparent_inputs().is_empty()
                && validated.verified_facts().transparent_outputs().is_empty(),
            "transparent graph relations are not measured by this shielded-only fixture mode"
        );
        let expected =
            unique_signature_locations(&node.single_review_diagnostic.required_signatures)?;
        let actual = validated
            .required_signatures()
            .iter()
            .map(|location| SignatureLocation {
                pool: review_pool_name(location.pool).to_owned(),
                action_index: location.action_index as usize,
            })
            .collect::<BTreeSet<_>>();
        ensure!(
            actual == expected,
            "native signature coordinates differ from manifest"
        );
        nodes.push(UnifiedNode {
            request: current_request,
            validated,
        });
    }
    let first = nodes.first().context("empty fixture")?;
    ensure!(
        nodes.iter().all(|node| {
            node.request.network == first.request.network
                && node.request.account_commitment == first.request.account_commitment
        }),
        "fixture requests do not share account and network"
    );

    let edges = derive_edges(&nodes)?;
    let expected_edges = manifest.node_count.saturating_sub(1);
    ensure!(
        edges.len() == expected_edges,
        "unexpected verified edge count: expected {expected_edges}, got {}",
        edges.len()
    );

    let operation_id = measurement_operation_id(manifest_descriptor, &manifest.fixture);
    let mut partitions = (0..nodes.len())
        .map(|index| (index, index + 1))
        .collect::<Vec<_>>();
    let singleton = build_candidate(operation_id, &nodes, &edges, &partitions)?;
    ensure!(
        singleton.iter().all(|geometry| geometry.fit),
        "an indivisible retained child exceeds the measured round limits"
    );
    let mut rejected_merges = Vec::new();
    let mut cursor = 0;
    while cursor + 1 < partitions.len() {
        let mut candidate = partitions.clone();
        candidate[cursor].1 = candidate[cursor + 1].1;
        candidate.remove(cursor + 1);
        match build_candidate(operation_id, &nodes, &edges, &candidate) {
            Ok(geometry) if geometry.iter().all(|round| round.fit) => partitions = candidate,
            Ok(geometry) => {
                let reasons = geometry
                    .iter()
                    .flat_map(|round| round.failures.iter().copied())
                    .collect::<BTreeSet<_>>();
                rejected_merges.push(json!({
                    "startOrdinal": partitions[cursor].0,
                    "endOrdinalExclusive": partitions[cursor + 1].1,
                    "reasons": reasons,
                }));
                cursor += 1;
            }
            Err(error) => {
                rejected_merges.push(json!({
                    "startOrdinal": partitions[cursor].0,
                    "endOrdinalExclusive": partitions[cursor + 1].1,
                    "reasons": [classify_candidate_error(&error)],
                }));
                cursor += 1;
            }
        }
    }
    let geometry = build_candidate(operation_id, &nodes, &edges, &partitions)?;
    ensure!(
        geometry.iter().all(|round| round.fit),
        "final candidate does not fit"
    );
    let manifest_wire = build_logical_manifest(operation_id, &nodes, &edges, &partitions)?;
    let manifest_bytes = manifest_wire.encode()?;
    let round_reports = partitions
        .iter()
        .zip(&geometry)
        .enumerate()
        .map(|(round_index, ((start, end), measured))| {
            json!({
                "roundIndex": round_index,
                "startOrdinal": start,
                "endOrdinalExclusive": end,
                "childCount": end - start,
                "pcztBytes": measured.pczt_bytes,
                "totalActions": measured.total_actions,
                "requiredSignatures": measured.required_signatures,
                "sumOfMemberReviewCborBytes": measured.sum_of_member_review_cbor_bytes,
                "aggregateReviewBytes": "not_implemented",
                "request": {
                    "canonicalBytes": measured.request_bytes,
                    "canonicalSha256": measured.request_sha256,
                    "primaryFrames200Bytes": measured.request_frames,
                    "primaryCycleDurationMsAt200ms": measured.request_frames * COMPANION_FRAME_INTERVAL_MS,
                    "maximumQrModules": measured.request_max_modules,
                },
                "placeholderResponse": {
                    "cryptographicallyValid": false,
                    "canonicalBytes": measured.response_bytes,
                    "canonicalSha256": measured.response_sha256,
                    "primaryFrames400Bytes": measured.response_frames,
                    "maximumQrModules": measured.response_max_modules,
                },
                "fit": measured.fit,
                "failures": measured.failures,
            })
        })
        .collect::<Vec<_>>();

    Ok(json!({
        "fixture": manifest.fixture,
        "producerManifest": descriptor_report(manifest_descriptor),
        "accountExport": descriptor_report(&manifest.account_export),
        "nodeCount": nodes.len(),
        "verifiedForwardEdgeCount": edges.len(),
        "expectedForwardEdgeCount": expected_edges,
        "logicalManifest": {
            "canonicalBytes": manifest_bytes.len(),
            "canonicalSha256": sha256_hex(&manifest_bytes),
            "digest": hex::encode(manifest_wire.digest().as_bytes()),
            "roundCount": partitions.len(),
        },
        "rejectedAdjacentMergeCount": rejected_merges.len(),
        "rejectedAdjacentMerges": rejected_merges,
        "rounds": round_reports,
        "allCandidateRoundsFitMeasuredStructuralLimits": true,
        "cryptographicResponseValidity": false,
    }))
}

fn derive_edges(nodes: &[UnifiedNode]) -> Result<Vec<MeasuredEdge>> {
    let mut outputs = BTreeMap::new();
    for (ordinal, node) in nodes.iter().enumerate() {
        for output in node.validated.verified_facts().shielded_outputs() {
            let Some(receiver) = output.receiver() else {
                continue;
            };
            let Some(role) = output.role() else {
                continue;
            };
            if role == OutputRoleV2::ExternalPayment {
                continue;
            }
            let pool = review_pool_id(output.pool())?;
            let key = (pool as u8, *output.note_commitment());
            ensure!(
                outputs
                    .insert(
                        key,
                        (
                            ordinal as u32,
                            output.action_index(),
                            output.value_zat(),
                            *receiver,
                        ),
                    )
                    .is_none(),
                "duplicate verified output commitment"
            );
        }
    }

    let mut consumed = BTreeSet::new();
    let mut edges = Vec::new();
    for (child_ordinal, node) in nodes.iter().enumerate() {
        for input in node.validated.verified_facts().shielded_inputs() {
            let pool = review_pool_id(input.pool())?;
            let key = (pool as u8, *input.note_commitment());
            let Some((parent_ordinal, parent_index, value_zat, receiver)) = outputs.get(&key)
            else {
                continue;
            };
            ensure!(
                *parent_ordinal < child_ordinal as u32,
                "dependency output is not from an earlier child"
            );
            ensure!(
                *value_zat == input.value_zat() && receiver == input.recipient(),
                "dependency value or receiver mismatch"
            );
            ensure!(
                consumed.insert(key),
                "dependency output is spent more than once"
            );
            edges.push(MeasuredEdge {
                parent_ordinal: *parent_ordinal,
                pool,
                parent_output_index: *parent_index,
                child_ordinal: child_ordinal as u32,
                child_input_index: input.action_index(),
            });
        }
    }
    edges.sort_by_key(|edge| {
        (
            edge.parent_ordinal,
            edge.pool as u8,
            edge.parent_output_index,
            edge.child_ordinal,
            edge.child_input_index,
        )
    });
    Ok(edges)
}

fn build_candidate(
    operation_id: LogicalOperationId,
    nodes: &[UnifiedNode],
    edges: &[MeasuredEdge],
    partitions: &[(usize, usize)],
) -> Result<Vec<RoundGeometry>> {
    let manifest = build_logical_manifest(operation_id, nodes, edges, partitions)?;
    partitions
        .iter()
        .enumerate()
        .map(|(round_index, (start, end))| {
            measure_round(&manifest, nodes, round_index, *start, *end)
        })
        .collect()
}

fn build_logical_manifest(
    operation_id: LogicalOperationId,
    nodes: &[UnifiedNode],
    edges: &[MeasuredEdge],
    partitions: &[(usize, usize)],
) -> Result<LogicalSigningManifest> {
    let first = nodes.first().context("empty logical operation")?;
    let children = nodes
        .iter()
        .enumerate()
        .map(|(ordinal, node)| {
            LogicalManifestChild::new(
                ordinal as u32,
                node.request.request_id,
                node.request.request_digest,
            )
        })
        .collect();
    let rounds = partitions
        .iter()
        .enumerate()
        .map(|(index, (start, end))| {
            LogicalManifestRound::new(index as u32, *start as u32, *end as u32)
        })
        .collect();
    let edges = edges
        .iter()
        .map(|edge| {
            LogicalManifestEdge::new(
                edge.parent_ordinal,
                edge.pool,
                edge.parent_output_index,
                edge.child_ordinal,
                edge.pool,
                edge.child_input_index,
            )
        })
        .collect();
    LogicalSigningManifest::new(
        operation_id,
        first.request.network,
        first.request.account_commitment,
        children,
        rounds,
        edges,
    )
    .context("construct logical manifest")
}

fn measure_round(
    manifest: &LogicalSigningManifest,
    nodes: &[UnifiedNode],
    round_index: usize,
    start: usize,
    end: usize,
) -> Result<RoundGeometry> {
    let children = nodes[start..end]
        .iter()
        .enumerate()
        .map(|(offset, node)| {
            SigningRoundRequestChild::new((start + offset) as u32, node.request.clone())
        })
        .collect();
    let prefix = placeholder_prefix_digest(manifest, round_index);
    let request = if round_index == 0 {
        SigningRoundRequest::round_zero(manifest.clone(), children)
    } else {
        SigningRoundRequest::later(
            manifest.operation_id(),
            manifest.network(),
            manifest.account_commitment(),
            manifest.digest(),
            round_index as u32,
            prefix,
            children,
        )
    }
    .context("construct signing round request")?;
    request
        .validate_against_manifest(manifest)
        .context("validate round against manifest")?;
    let request_bytes = request.encode()?;
    let request_transport = round_request_transport(&request)?;

    let mut response_items = Vec::with_capacity(end - start);
    for node in &nodes[start..end] {
        let signatures = node
            .validated
            .required_signatures()
            .iter()
            .map(|location| {
                Ok(ActionSignature {
                    pool: review_pool_id(location.pool)?,
                    action_index: location.action_index,
                    signature: [0xA5; 64],
                })
            })
            .collect::<Result<Vec<_>>>()?;
        let response = SigningResponse::new(
            node.request.request_id,
            node.request.account_commitment,
            node.request.request_digest,
            *node.validated.review_hash(),
            signatures,
        )?;
        response_items.push(SigningRoundResponseItem::new((response).signatures));
    }
    let response = SigningRoundResponse::new(
        &request,
        placeholder_review_hash(manifest, round_index),
        prefix,
        response_items,
    )?;
    let response_bytes = response.encode()?;
    let response_transport = round_response_transport(&response)?;

    let policy = SpendPolicyV2::provisional(manifest.network());
    let pczt_bytes = nodes[start..end]
        .iter()
        .map(|node| node.request.pczt().len())
        .sum::<usize>();
    let total_actions = nodes[start..end]
        .iter()
        .map(|node| node.validated.review().resource_usage.total_actions as usize)
        .sum::<usize>();
    let required_signatures = nodes[start..end]
        .iter()
        .map(|node| node.validated.required_signatures().len())
        .sum::<usize>();
    let mut per_pool_actions = BTreeMap::<u8, usize>::new();
    for node in &nodes[start..end] {
        for count in &node.validated.review().action_counts {
            *per_pool_actions.entry(count.pool as u8).or_default() += count.actions as usize;
        }
    }
    let sum_of_member_review_cbor_bytes = nodes[start..end]
        .iter()
        .map(|node| node.validated.review().resource_usage.review_cbor_bytes as usize)
        .sum::<usize>();
    let mut failures = Vec::new();
    if pczt_bytes > MAX_PCZT_BYTES {
        failures.push("pczt-bytes");
    }
    if total_actions > policy.max_total_actions {
        failures.push("total-actions");
    }
    if per_pool_actions
        .values()
        .any(|actions| *actions > policy.max_actions_per_pool)
    {
        failures.push("actions-per-pool");
    }
    if required_signatures > policy.max_required_signatures {
        failures.push("required-signatures");
    }
    if request_bytes.len() > MAX_ENVELOPE_BYTES {
        failures.push("request-envelope-bytes");
    }
    if request_transport.0 > MAX_COMPANION_REQUEST_FRAMES {
        failures.push("request-primary-frames");
    }
    if response_bytes.len() > MAX_ENVELOPE_BYTES {
        failures.push("response-envelope-bytes");
    }
    if response_transport.0 > MAX_VAULT_RESPONSE_FRAMES {
        failures.push("response-primary-frames");
    }
    if response_transport.1 > MAX_VAULT_QR_MODULES {
        failures.push("response-qr-modules");
    }

    Ok(RoundGeometry {
        request_bytes: request_bytes.len(),
        request_sha256: sha256_hex(&request_bytes),
        request_frames: request_transport.0,
        request_max_modules: request_transport.1,
        response_bytes: response_bytes.len(),
        response_sha256: sha256_hex(&response_bytes),
        response_frames: response_transport.0,
        response_max_modules: response_transport.1,
        pczt_bytes,
        total_actions,
        required_signatures,
        sum_of_member_review_cbor_bytes,
        fit: failures.is_empty(),
        failures,
    })
}

fn classify_candidate_error(error: &anyhow::Error) -> &'static str {
    let message = format!("{error:#}");
    if message.contains("PCZT bytes") || message.contains("PcztTooLarge") {
        "pczt-bytes"
    } else if message.contains("signature") || message.contains("ActionSignatureCount") {
        "required-signatures"
    } else if message.contains("Fragment") || message.contains("UR") {
        "ur-transport-bound"
    } else if message.contains("Envelope") || message.contains("envelope") {
        "envelope-bytes"
    } else if message.contains("manifest") {
        "manifest-binding-or-size"
    } else {
        "typed-codec-bound"
    }
}

fn round_request_transport(request: &SigningRoundRequest) -> Result<(usize, usize)> {
    let encoder =
        UrFragmentEncoder::for_signing_round_request(request, COMPANION_FRAGMENT_DATA_BYTES)?;
    measure_typed_encoder(encoder)
}

fn round_response_transport(response: &SigningRoundResponse) -> Result<(usize, usize)> {
    let encoder = UrFragmentEncoder::for_signing_round_response(
        response,
        VAULT_RESPONSE_FRAGMENT_DATA_BYTES,
    )?;
    measure_typed_encoder(encoder)
}

fn measure_typed_encoder(mut encoder: UrFragmentEncoder) -> Result<(usize, usize)> {
    let count = encoder.fragment_count();
    let mut maximum_modules = 0;
    for _ in 0..count {
        let frame = encoder.next_fragment()?;
        let qr = QrCode::with_error_correction_level(frame.as_bytes(), EcLevel::M)
            .context("encode QR geometry")?;
        maximum_modules = maximum_modules.max(qr.width());
    }
    Ok((count, maximum_modules))
}

fn placeholder_prefix_digest(
    manifest: &LogicalSigningManifest,
    round_index: usize,
) -> AcceptedPrefixDigest {
    AcceptedPrefixDigest::new(tagged_placeholder(
        b"measurement-only-prefix-placeholder-v1\0",
        manifest,
        round_index,
    ))
}

fn placeholder_review_hash(manifest: &LogicalSigningManifest, round_index: usize) -> ReviewHash {
    ReviewHash::new(tagged_placeholder(
        b"measurement-only-review-placeholder-v1\0",
        manifest,
        round_index,
    ))
}

fn tagged_placeholder(
    domain: &[u8],
    manifest: &LogicalSigningManifest,
    round_index: usize,
) -> [u8; 32] {
    let mut hash = Sha256::new();
    hash.update(domain);
    hash.update(manifest.digest().as_bytes());
    hash.update((round_index as u64).to_be_bytes());
    hash.finalize().into()
}

fn measurement_operation_id(manifest: &FileDescriptor, fixture: &str) -> LogicalOperationId {
    let mut hash = Sha256::new();
    hash.update(b"seal-test-host/d10-measurement-operation/v1\0");
    hash.update(manifest.sha256.as_bytes());
    hash.update(fixture.as_bytes());
    LogicalOperationId::new(hash.finalize().into())
}

fn review_pool_id(pool: ReviewPoolV2) -> Result<PoolId> {
    match pool {
        ReviewPoolV2::Transparent => Ok(PoolId::Transparent),
        ReviewPoolV2::Orchard => Ok(PoolId::Orchard),
        ReviewPoolV2::Ironwood => Ok(PoolId::Ironwood),
        ReviewPoolV2::Sapling => anyhow::bail!("Sapling is unsupported"),
    }
}

fn review_pool_name(pool: ReviewPoolV2) -> &'static str {
    match pool {
        ReviewPoolV2::Transparent => "Transparent",
        ReviewPoolV2::Sapling => "Sapling",
        ReviewPoolV2::Orchard => "Orchard",
        ReviewPoolV2::Ironwood => "Ironwood",
    }
}

fn inspect_root(root: &Path) -> Result<Value> {
    let root = root
        .canonicalize()
        .with_context(|| format!("canonicalize fixture root {}", root.display()))?;
    ensure!(root.is_dir(), "fixture root is not a directory");

    let index_path = root.join("INDEX.json");
    let index_bytes = read_bounded_regular(&index_path, MAX_INDEX_BYTES, "INDEX")?;
    let index: Index = serde_json::from_slice(&index_bytes).context("parse INDEX")?;
    index.validate_current_derivation()?;
    ensure!(index.schema == INDEX_SCHEMA, "unexpected INDEX schema");
    ensure!(
        index.fixtures.len() == EXPECTED_FIXTURES.len(),
        "unexpected fixture count"
    );
    let actual_names = index
        .fixtures
        .iter()
        .map(|fixture| fixture.fixture.as_str())
        .collect::<BTreeSet<_>>();
    let expected_names = EXPECTED_FIXTURES
        .iter()
        .map(|(name, _)| *name)
        .collect::<BTreeSet<_>>();
    ensure!(actual_names == expected_names, "unexpected fixture set");

    let expected_counts = EXPECTED_FIXTURES.into_iter().collect::<BTreeMap<_, _>>();
    let mut fixtures = Vec::with_capacity(index.fixtures.len());
    for fixture in &index.fixtures {
        let fixture_root = checked_join(&root, Path::new(&fixture.fixture))?;
        let manifest_path = checked_join(&fixture_root, Path::new(&fixture.manifest.path))?;
        let manifest_bytes = verify_descriptor(
            &manifest_path,
            &fixture.manifest,
            MAX_MANIFEST_BYTES,
            "manifest",
        )?;
        let manifest: Manifest = serde_json::from_slice(&manifest_bytes)
            .with_context(|| format!("parse {} manifest", fixture.fixture))?;
        ensure!(
            manifest.fixture == fixture.fixture,
            "manifest fixture mismatch"
        );
        ensure!(manifest.source == index.source, "manifest source mismatch");
        ensure!(
            manifest.node_count == expected_counts[fixture.fixture.as_str()]
                && manifest.nodes.len() == manifest.node_count,
            "manifest node count mismatch"
        );
        let expected_indices = (0..manifest.node_count).collect::<BTreeSet<_>>();
        let actual_indices = manifest
            .nodes
            .iter()
            .map(|node| node.local_pczt_index)
            .collect::<BTreeSet<_>>();
        ensure!(
            actual_indices == expected_indices,
            "node indices are not contiguous"
        );

        let nodes = manifest
            .nodes
            .iter()
            .map(|node| inspect_node(&fixture_root, node))
            .collect::<Result<Vec<_>>>()?;
        fixtures.push(json!({
            "fixture": manifest.fixture,
            "manifestSchema": manifest.schema,
            "manifest": descriptor_report(&fixture.manifest),
            "nodeCount": manifest.node_count,
            "nodes": nodes,
        }));
    }

    Ok(json!({
        "schema": "vault.d10-retained-producer-resource-measurement.v1",
        "scope": "retained single-request PCZTs only",
        "source": index.source,
        "index": {
            "path": "INDEX.json",
            "bytes": index_bytes.len(),
            "sha256": sha256_hex(&index_bytes),
        },
        "transport": {
            "urType": vault_protocol::UrMessageType::SignRequest.as_str(),
            "companionFragmentDataBytes": COMPANION_FRAGMENT_DATA_BYTES,
            "companionFrameIntervalMs": COMPANION_FRAME_INTERVAL_MS,
            "vaultProtocolDefaultFragmentDataBytes": DEFAULT_FRAGMENT_DATA_BYTES,
            "mode": "primary cycle only",
            "opticalTimingClaim": false,
        },
        "fixtures": fixtures,
        "futureD10": {
            "manifestBytes": "not_implemented",
            "prefixBytes": "not_implemented",
            "aggregateEnvelopeBytes": "not_implemented",
            "roundEnvelopeBytes": "not_implemented",
            "cumulativeMemoryBytes": "not_implemented",
        },
    }))
}

fn inspect_node(root: &Path, node: &Node) -> Result<Value> {
    let original_bytes = verify_relative(root, &node.original, "original PCZT")?;
    let compact_bytes = verify_relative(root, &node.compact, "compact PCZT")?;
    let resolved_bytes = verify_relative(root, &node.resolved, "resolved PCZT")?;
    let request_bytes = verify_relative(root, &node.single_request, "single request")?;

    let original = parse_pczt(&original_bytes, "original PCZT")?;
    let compact = parse_pczt(&compact_bytes, "compact PCZT")?;
    let resolved = parse_pczt(&resolved_bytes, "resolved PCZT")?;
    let original_counts = counts(&original);
    let compact_counts = counts(&compact);
    let resolved_counts = counts(&resolved);
    ensure!(
        count_tuple(original_counts) == count_tuple(compact_counts)
            && count_tuple(original_counts) == count_tuple(resolved_counts),
        "original/compact/resolved action counts differ"
    );

    let message = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::SignRequest.as_str(),
        &request_bytes,
    )
    .context("decode retained single request")?;
    let Message::SigningRequest(request) = &message else {
        anyhow::bail!("retained single request has the wrong message kind")
    };
    ensure!(
        request.pczt() == compact_bytes,
        "single request PCZT differs from compact view"
    );
    ensure!(
        message.encode()? == request_bytes,
        "single request is not canonical"
    );
    let native_required =
        unique_signature_locations(&node.single_review_diagnostic.required_signatures)?;
    let original_unsigned = unsigned_locations(&original);
    let compact_unsigned = unsigned_locations(&compact);
    let resolved_unsigned = unsigned_locations(&resolved);

    Ok(json!({
        "index": node.local_pczt_index,
        "role": node.role,
        "files": {
            "original": descriptor_report(&node.original),
            "compact": descriptor_report(&node.compact),
            "resolved": descriptor_report(&node.resolved),
            "singleRequest": descriptor_report(&node.single_request),
        },
        "actions": counts_json(original_counts),
        "viewsAgreeOnActionCounts": true,
        "signatureCoordinates": {
            "nativeVerifiedRequired": native_required,
            "rawUnsigned": {
                "original": original_unsigned,
                "compact": compact_unsigned,
                "resolved": resolved_unsigned,
            },
            "rawOriginalEqualsNativeRequired": original_unsigned == native_required,
            "rawCompactEqualsNativeRequired": compact_unsigned == native_required,
            "rawResolvedEqualsNativeRequired": resolved_unsigned == native_required,
        },
        "singleRequestTransport": {
            "canonicalBytes": request_bytes.len(),
            "canonicalSha256": sha256_hex(&request_bytes),
            "companion200BytePrimaryCycle": transport_report(
                &message,
                COMPANION_FRAGMENT_DATA_BYTES,
                Some(COMPANION_FRAME_INTERVAL_MS),
            ),
            "vaultProtocolDefaultPrimaryCycle": transport_report(
                &message,
                DEFAULT_FRAGMENT_DATA_BYTES,
                None,
            ),
        },
    }))
}

fn transport_report(
    message: &Message,
    fragment_data_bytes: usize,
    interval_ms: Option<usize>,
) -> Value {
    let mut encoder = match UrFragmentEncoder::new(message, fragment_data_bytes) {
        Ok(encoder) => encoder,
        Err(error) => {
            return json!({
                "status": "rejected",
                "fragmentDataBytes": fragment_data_bytes,
                "error": format!("{error:?}"),
            });
        }
    };
    let fragment_count = encoder.fragment_count();
    let mut fragments = Vec::with_capacity(fragment_count);
    for _ in 0..fragment_count {
        match encoder.next_fragment() {
            Ok(fragment) => fragments.push(fragment),
            Err(error) => {
                return json!({
                    "status": "rejected",
                    "fragmentDataBytes": fragment_data_bytes,
                    "error": format!("{error:?}"),
                });
            }
        }
    }
    json!({
        "status": "measured",
        "fragmentDataBytes": fragment_data_bytes,
        "fragmentCount": fragment_count,
        "totalFragmentCharacters": fragments.iter().map(String::len).sum::<usize>(),
        "minimumFragmentCharacters": fragments.iter().map(String::len).min().unwrap(),
        "maximumFragmentCharacters": fragments.iter().map(String::len).max().unwrap(),
        "primaryCycleDurationMsAtConfiguredInterval": interval_ms.map(|interval| fragment_count * interval),
        "opticalCompletionClaim": false,
    })
}

fn parse_pczt(bytes: &[u8], label: &str) -> Result<Pczt> {
    Pczt::parse(bytes).map_err(|error| anyhow::anyhow!("parse {label}: {error:?}"))
}

fn counts(pczt: &Pczt) -> Counts {
    Counts {
        transparent_inputs: pczt.transparent().inputs().len(),
        transparent_outputs: pczt.transparent().outputs().len(),
        sapling_spends: pczt.sapling().spends().len(),
        sapling_outputs: pczt.sapling().outputs().len(),
        orchard_actions: pczt.orchard().actions().len(),
        ironwood_actions: pczt.ironwood().actions().len(),
    }
}

fn count_tuple(counts: Counts) -> [usize; 6] {
    [
        counts.transparent_inputs,
        counts.transparent_outputs,
        counts.sapling_spends,
        counts.sapling_outputs,
        counts.orchard_actions,
        counts.ironwood_actions,
    ]
}

fn counts_json(counts: Counts) -> Value {
    json!({
        "transparentInputs": counts.transparent_inputs,
        "transparentOutputs": counts.transparent_outputs,
        "saplingSpends": counts.sapling_spends,
        "saplingOutputs": counts.sapling_outputs,
        "orchardActions": counts.orchard_actions,
        "ironwoodActions": counts.ironwood_actions,
    })
}

fn unsigned_locations(pczt: &Pczt) -> BTreeSet<SignatureLocation> {
    pczt.orchard()
        .actions()
        .iter()
        .enumerate()
        .filter(|(_, action)| action.spend().spend_auth_sig().is_none())
        .map(|(action_index, _)| SignatureLocation {
            pool: "Orchard".to_owned(),
            action_index,
        })
        .chain(
            pczt.ironwood()
                .actions()
                .iter()
                .enumerate()
                .filter(|(_, action)| action.spend().spend_auth_sig().is_none())
                .map(|(action_index, _)| SignatureLocation {
                    pool: "Ironwood".to_owned(),
                    action_index,
                }),
        )
        .collect()
}

fn unique_signature_locations(
    locations: &[SignatureLocation],
) -> Result<BTreeSet<SignatureLocation>> {
    let unique = locations.iter().cloned().collect::<BTreeSet<_>>();
    ensure!(
        unique.len() == locations.len(),
        "native required signatures contain duplicates"
    );
    Ok(unique)
}

fn verify_relative(root: &Path, descriptor: &FileDescriptor, label: &str) -> Result<Vec<u8>> {
    let path = checked_join(root, Path::new(&descriptor.path))?;
    verify_descriptor(&path, descriptor, MAX_INPUT_BYTES, label)
}

fn verify_descriptor(
    path: &Path,
    descriptor: &FileDescriptor,
    maximum: usize,
    label: &str,
) -> Result<Vec<u8>> {
    ensure!(
        descriptor.bytes <= maximum,
        "{label} descriptor is oversized"
    );
    let bytes = read_bounded_regular(path, maximum, label)?;
    ensure!(
        bytes.len() == descriptor.bytes,
        "{label} byte length mismatch"
    );
    ensure!(
        sha256_hex(&bytes) == descriptor.sha256,
        "{label} SHA-256 mismatch"
    );
    Ok(bytes)
}

fn read_bounded_regular(path: &Path, maximum: usize, label: &str) -> Result<Vec<u8>> {
    let metadata = fs::symlink_metadata(path)
        .with_context(|| format!("read {label} metadata at {}", path.display()))?;
    ensure!(
        metadata.file_type().is_file(),
        "{label} is not a regular file"
    );
    ensure!(metadata.len() <= maximum as u64, "{label} is oversized");
    let mut bytes = Vec::with_capacity((metadata.len() as usize).min(4096));
    File::open(path)
        .with_context(|| format!("open {label} at {}", path.display()))?
        .take(maximum as u64 + 1)
        .read_to_end(&mut bytes)?;
    ensure!(bytes.len() <= maximum, "{label} is oversized");
    Ok(bytes)
}

fn checked_join(root: &Path, relative: &Path) -> Result<PathBuf> {
    ensure!(!relative.as_os_str().is_empty(), "empty relative path");
    ensure!(
        relative
            .components()
            .all(|component| matches!(component, Component::Normal(_))),
        "unsafe relative path {}",
        relative.display()
    );
    let joined = root.join(relative);
    let canonical = joined
        .canonicalize()
        .with_context(|| format!("canonicalize {}", joined.display()))?;
    ensure!(canonical.starts_with(root), "path escapes fixture root");
    Ok(canonical)
}

fn descriptor_report(descriptor: &FileDescriptor) -> Value {
    json!({
        "path": descriptor.path,
        "bytes": descriptor.bytes,
        "sha256": descriptor.sha256,
    })
}

fn sha256_hex(bytes: &[u8]) -> String {
    hex::encode(Sha256::digest(bytes))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_descriptor_tampering_and_existing_output() {
        let temp = tempfile::tempdir().unwrap();
        let input = temp.path().join("input");
        fs::write(&input, b"retained bytes").unwrap();
        let descriptor = FileDescriptor {
            path: "input".to_owned(),
            bytes: 14,
            sha256: sha256_hex(b"retained bytes"),
        };
        verify_descriptor(&input, &descriptor, 32, "test input").unwrap();
        fs::write(&input, b"changed bytes!").unwrap();
        assert!(
            verify_descriptor(&input, &descriptor, 32, "test input")
                .unwrap_err()
                .to_string()
                .contains("SHA-256 mismatch")
        );

        let output = temp.path().join("report.json");
        fs::write(&output, b"keep").unwrap();
        assert!(
            OpenOptions::new()
                .write(true)
                .create_new(true)
                .open(&output)
                .is_err()
        );
        assert_eq!(fs::read(&output).unwrap(), b"keep");
    }

    #[test]
    fn retained_direct_fixture_preserves_counts_and_signature_comparison() {
        let root =
            Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/approved-schedule-producer");
        let report = inspect_root(&root).unwrap();
        let fixtures = report["fixtures"].as_array().unwrap();
        assert_eq!(fixtures.len(), 4);
        let direct = fixtures
            .iter()
            .find(|fixture| fixture["fixture"] == "direct-canonical")
            .unwrap();
        assert_eq!(direct["nodeCount"], 1);
        assert_eq!(direct["nodes"][0]["actions"]["saplingSpends"], 0);
        assert_eq!(direct["nodes"][0]["actions"]["saplingOutputs"], 0);
        assert_eq!(
            direct["nodes"][0]["signatureCoordinates"]["rawOriginalEqualsNativeRequired"],
            true
        );
        assert_eq!(
            report["futureD10"]["aggregateEnvelopeBytes"],
            "not_implemented"
        );
    }

    #[test]
    fn request_mode_measures_a_retained_current_request() {
        let request = Path::new(env!("CARGO_MANIFEST_DIR")).join(
            "../../fixtures/approved-schedule-producer/direct-canonical/nodes/000/single-request.cbor",
        );
        let report =
            inspect_request_file(&request, vault_protocol::UrMessageType::SignRequest).unwrap();
        assert_eq!(
            report["schema"],
            "vault.existing-request-resource-measurement.v1"
        );
        assert_eq!(
            report["input"]["urType"],
            vault_protocol::UrMessageType::SignRequest.as_str()
        );
        assert_eq!(
            report["transport"]["companion200BytePrimaryCycle"]["status"],
            "measured"
        );
        assert_eq!(report["futureD10"], "not_supported");
    }

    #[test]
    fn duplicate_native_signature_coordinates_are_rejected() {
        let values = [
            SignatureLocation {
                pool: "Orchard".to_owned(),
                action_index: 3,
            },
            SignatureLocation {
                pool: "Orchard".to_owned(),
                action_index: 3,
            },
        ];
        assert!(
            unique_signature_locations(&values)
                .unwrap_err()
                .to_string()
                .contains("duplicates")
        );
    }

    #[test]
    fn unified_rounds_flag_is_explicit_and_exclusive() {
        let (mode, output) = parse_args_from(["--unified-rounds".to_owned()]).unwrap();
        assert!(matches!(mode, InputMode::UnifiedRounds(_)));
        assert!(output.is_none());

        let error = parse_args_from([
            "--unified-rounds".to_owned(),
            "--request".to_owned(),
            "request.cbor".to_owned(),
        ])
        .unwrap_err();
        assert!(
            error
                .to_string()
                .contains("--unified-rounds and --request are mutually exclusive")
        );

        let (mode, _) = parse_args_from(Vec::<String>::new()).unwrap();
        assert!(matches!(mode, InputMode::FixtureRoot(_)));
    }

    #[test]
    fn actual_producer_graphs_bind_round_codecs_and_placeholder_geometry() {
        let root =
            Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/approved-schedule-producer");
        let report = inspect_unified_rounds(&root).unwrap();
        assert_eq!(
            report["schema"],
            "vault.d10-unified-round-geometry-measurement.v1"
        );
        assert_eq!(report["responseEvidence"]["cryptographicallyValid"], false);
        assert_eq!(
            report["responseEvidence"]["mobileRenderAcceptance"],
            "not_implemented"
        );
        let fixtures = report["fixtures"].as_array().unwrap();
        assert_eq!(fixtures.len(), 4);
        for fixture in fixtures {
            let nodes = fixture["nodeCount"].as_u64().unwrap();
            assert_eq!(
                fixture["verifiedForwardEdgeCount"].as_u64().unwrap(),
                nodes - 1
            );
            assert_eq!(fixture["cryptographicResponseValidity"], false);
            for round in fixture["rounds"].as_array().unwrap() {
                assert_eq!(round["fit"], true);
                assert_eq!(
                    round["placeholderResponse"]["cryptographicallyValid"],
                    false
                );
                assert!(
                    round["request"]["primaryFrames200Bytes"].as_u64().unwrap()
                        <= MAX_COMPANION_REQUEST_FRAMES as u64
                );
                assert!(
                    round["placeholderResponse"]["primaryFrames400Bytes"]
                        .as_u64()
                        .unwrap()
                        <= MAX_VAULT_RESPONSE_FRAMES as u64
                );
                assert!(
                    round["placeholderResponse"]["maximumQrModules"]
                        .as_u64()
                        .unwrap()
                        <= MAX_VAULT_QR_MODULES as u64
                );
            }
        }
        let multi_stage = fixtures
            .iter()
            .find(|fixture| fixture["fixture"] == "multi-stage")
            .unwrap();
        assert!(
            multi_stage["logicalManifest"]["roundCount"]
                .as_u64()
                .unwrap()
                > 1
        );
        assert!(multi_stage["rejectedAdjacentMergeCount"].as_u64().unwrap() > 0);
    }
}
