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
use seal_protocol::{DEFAULT_FRAGMENT_DATA_BYTES, Message, UrFragmentEncoder};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};

const INDEX_SCHEMA: &str = "vizor.producer-approved-schedule.index.v1";
const MAX_INDEX_BYTES: usize = 64 * 1024;
const MAX_MANIFEST_BYTES: usize = 256 * 1024;
const MAX_INPUT_BYTES: usize = 128 * 1024;
const COMPANION_FRAGMENT_DATA_BYTES: usize = 200;
const COMPANION_FRAME_INTERVAL_MS: usize = 200;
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

enum InputMode {
    FixtureRoot(PathBuf),
    Request(PathBuf),
}

fn main() -> Result<()> {
    let (input, output) = parse_args()?;
    let report = match input {
        InputMode::FixtureRoot(fixture_root) => inspect_root(&fixture_root)?,
        InputMode::Request(request) => inspect_request_file(&request)?,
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
    let mut fixture_root = None;
    let mut request = None;
    let mut output = None;
    let mut args = env::args().skip(1);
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
            _ => anyhow::bail!("unknown argument {arg:?}"),
        }
    }
    ensure!(
        fixture_root.is_none() || request.is_none(),
        "--fixture-root and --request are mutually exclusive"
    );
    let default_root =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/approved-schedule-producer");
    let input = match request {
        Some(request) => InputMode::Request(request),
        None => InputMode::FixtureRoot(fixture_root.unwrap_or(default_root)),
    };
    Ok((input, output))
}

fn inspect_request_file(path: &Path) -> Result<Value> {
    let request_bytes = read_bounded_regular(path, MAX_INPUT_BYTES, "request")?;
    let message = Message::decode(&request_bytes)
        .context("decode current seal-protocol request; future D10 formats are not supported")?;
    let kind = request_kind(&message).context("message is not a current request")?;
    ensure!(
        message.encode()? == request_bytes,
        "request is not canonical"
    );
    Ok(json!({
        "schema": "seal.existing-request-resource-measurement.v1",
        "scope": "one existing seal-protocol request",
        "input": {
            "path": path.display().to_string(),
            "bytes": request_bytes.len(),
            "sha256": sha256_hex(&request_bytes),
            "messageKind": kind,
        },
        "transport": {
            "companion200BytePrimaryCycle": transport_report(
                &message,
                COMPANION_FRAGMENT_DATA_BYTES,
                Some(COMPANION_FRAME_INTERVAL_MS),
            ),
            "sealProtocolDefaultPrimaryCycle": transport_report(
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
        Message::IndependentBatchRequest(_) => Some("independent-batch-request"),
        Message::LinkedTexRequest(_) => Some("linked-tex-request"),
        Message::TransparentOperationRequest(_) => Some("transparent-operation-request"),
        Message::AccountExport(_)
        | Message::SigningResponse(_)
        | Message::IndependentBatchResponse(_)
        | Message::TexAccountExtension(_)
        | Message::LinkedTexResponse(_)
        | Message::AccountPairingEnvelopeV1(_)
        | Message::TransparentOperationResponse(_) => None,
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
        "schema": "seal.d10-retained-producer-resource-measurement.v1",
        "scope": "retained single-request PCZTs only",
        "source": index.source,
        "index": {
            "path": "INDEX.json",
            "bytes": index_bytes.len(),
            "sha256": sha256_hex(&index_bytes),
        },
        "transport": {
            "urType": seal_protocol::UR_TYPE,
            "companionFragmentDataBytes": COMPANION_FRAGMENT_DATA_BYTES,
            "companionFrameIntervalMs": COMPANION_FRAME_INTERVAL_MS,
            "sealProtocolDefaultFragmentDataBytes": DEFAULT_FRAGMENT_DATA_BYTES,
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

    let message = Message::decode(&request_bytes).context("decode retained single request")?;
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
            "sealProtocolDefaultPrimaryCycle": transport_report(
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
        let report = inspect_request_file(&request).unwrap();
        assert_eq!(
            report["schema"],
            "seal.existing-request-resource-measurement.v1"
        );
        assert_eq!(report["input"]["messageKind"], "signing-request");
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
}
