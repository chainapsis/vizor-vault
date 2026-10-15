//! Test-only projection of producer migration graphs from their actual PCZTs.
//!
//! This is evidence for a future atomic operation contract. It is deliberately
//! not an admission API and does not enable dependent signing in production.

use std::{collections::BTreeSet, fs, path::Path};

use orchard::{Note, note::ExtractedNoteCommitment, value::NoteValue};
use pczt::{Pczt, roles::verifier::Verifier};
use seal_protocol::PoolId;
use serde_json::Value;
use sha2::{Digest as _, Sha256};

use crate::{AccountContext, NetworkId, transaction_effect_hash};

const FIXTURE_SEED: [u8; 32] = [0; 32];
const LINK_DOMAIN: &[u8] = b"VizorGraphLinkV1";
const OPERATION_DOMAIN: &[u8] = b"VizorGraphProjectionV1";

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
enum NodeCoordinate {
    Stage { stage: u32, depth: u32 },
    ScheduledPart { part: u32 },
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct CandidateNode {
    fixture: String,
    coordinate: NodeCoordinate,
    scheduled_height: u32,
    target_height: u32,
    claimed_effecting_txid: Option<[u8; 32]>,
    claimed_parent_txid: Option<[u8; 32]>,
    claimed_parent_output: Option<u32>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct InputFact {
    pool: PoolId,
    action: u32,
    value: u64,
    nullifier: [u8; 32],
    recipient: [u8; 43],
    rho: [u8; 32],
    rseed: [u8; 32],
    commitment: [u8; 32],
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct OutputFact {
    pool: PoolId,
    action: u32,
    value: u64,
    nullifier: [u8; 32],
    recipient: [u8; 43],
    rho: [u8; 32],
    rseed: [u8; 32],
    commitment: [u8; 32],
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct ProjectedNode {
    candidate: CandidateNode,
    effecting_txid: [u8; 32],
    inputs: Vec<InputFact>,
    outputs: Vec<OutputFact>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct InternalEdge {
    pool: PoolId,
    parent: usize,
    parent_action: u32,
    child: usize,
    child_action: u32,
    value: u64,
    receiver: [u8; 43],
    note_commitment: [u8; 32],
    nullifier: [u8; 32],
    spend_link: [u8; 32],
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct ExternalOwnedRoot {
    pool: PoolId,
    node: usize,
    action: u32,
    value: u64,
    note_commitment: [u8; 32],
    nullifier: [u8; 32],
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct OperationProjection {
    nodes: Vec<ProjectedNode>,
    edges: Vec<InternalEdge>,
    roots: Vec<ExternalOwnedRoot>,
    digest: [u8; 32],
}

#[derive(Debug, PartialEq, Eq)]
enum ProjectionError {
    Fixture(String),
    InvalidPczt(String),
    ForeignOrMalformedSpend(String),
    MissingInternalEdge(String),
    DuplicateInternalOutput,
    ParentClaimMismatch(String),
    CoordinateOrder,
}

/// Models protected test custody without exposing seed bytes to the projection.
struct SyntheticProtectedAccount(AccountContext);

impl SyntheticProtectedAccount {
    fn open() -> Self {
        Self(
            AccountContext::from_synthetic_seed(NetworkId::Testnet, &FIXTURE_SEED)
                .expect("fixture account derives"),
        )
    }

    fn context(&self) -> &AccountContext {
        &self.0
    }
}

fn fixture_root() -> std::path::PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/producer-contract")
}

fn decode_hash(value: &str) -> Result<[u8; 32], ProjectionError> {
    if value.len() != 64 {
        return Err(ProjectionError::Fixture("hash length".to_owned()));
    }
    let mut decoded = [0; 32];
    for (index, byte) in decoded.iter_mut().enumerate() {
        *byte = u8::from_str_radix(&value[index * 2..index * 2 + 2], 16)
            .map_err(|_| ProjectionError::Fixture("hash encoding".to_owned()))?;
    }
    Ok(decoded)
}

fn number(details: &Value, field: &str) -> Result<u32, ProjectionError> {
    details[field]
        .as_u64()
        .and_then(|value| u32::try_from(value).ok())
        .ok_or_else(|| ProjectionError::Fixture(format!("missing {field}")))
}

fn load_candidates(graph_name: &str) -> Result<Vec<CandidateNode>, ProjectionError> {
    let bytes = fs::read(fixture_root().join(graph_name))
        .map_err(|error| ProjectionError::Fixture(error.to_string()))?;
    let graph: Value = serde_json::from_slice(&bytes)
        .map_err(|error| ProjectionError::Fixture(error.to_string()))?;
    let mut nodes = Vec::new();
    for entry in graph["stages"]
        .as_array()
        .ok_or_else(|| ProjectionError::Fixture("stages".to_owned()))?
    {
        let details = &entry["details"];
        nodes.push(CandidateNode {
            fixture: entry["fixture"]
                .as_str()
                .ok_or_else(|| ProjectionError::Fixture("stage fixture".to_owned()))?
                .to_owned(),
            coordinate: NodeCoordinate::Stage {
                stage: number(details, "stage_index")?,
                depth: number(details, "depth")?,
            },
            scheduled_height: number(details, "scheduled_height")?,
            target_height: number(details, "target_height")?,
            claimed_effecting_txid: Some(decode_hash(
                details["expected_txid"]
                    .as_str()
                    .ok_or_else(|| ProjectionError::Fixture("expected txid".to_owned()))?,
            )?),
            claimed_parent_txid: None,
            claimed_parent_output: None,
        });
    }
    for entry in graph["children"]
        .as_array()
        .ok_or_else(|| ProjectionError::Fixture("children".to_owned()))?
    {
        let details = &entry["details"];
        nodes.push(CandidateNode {
            fixture: entry["fixture"]
                .as_str()
                .ok_or_else(|| ProjectionError::Fixture("child fixture".to_owned()))?
                .to_owned(),
            coordinate: NodeCoordinate::ScheduledPart {
                part: number(details, "part_index")?,
            },
            scheduled_height: number(details, "scheduled_height")?,
            target_height: number(details, "target_height")?,
            claimed_effecting_txid: None,
            claimed_parent_txid: Some(decode_hash(
                details["parent_txid"]
                    .as_str()
                    .ok_or_else(|| ProjectionError::Fixture("parent txid".to_owned()))?,
            )?),
            claimed_parent_output: Some(number(details, "parent_output_index")?),
        });
    }
    Ok(nodes)
}

fn project_node(
    candidate: CandidateNode,
    account: &AccountContext,
) -> Result<ProjectedNode, ProjectionError> {
    let bytes = fs::read(fixture_root().join(&candidate.fixture).join("signer.pczt"))
        .map_err(|error| ProjectionError::Fixture(error.to_string()))?;
    let mut pczt =
        Pczt::parse(&bytes).map_err(|error| ProjectionError::InvalidPczt(format!("{error:?}")))?;
    pczt.resolve_fields()
        .map_err(|error| ProjectionError::InvalidPczt(format!("{error:?}")))?;
    let effecting_txid = transaction_effect_hash(pczt.clone())
        .map_err(|error| ProjectionError::InvalidPczt(error.to_string()))?;
    if let Some(expected) = candidate.claimed_effecting_txid
        && !(expected == effecting_txid || expected.into_iter().rev().eq(effecting_txid))
    {
        return Err(ProjectionError::ParentClaimMismatch(
            candidate.fixture.clone(),
        ));
    }
    let mut inputs = Vec::new();
    let mut outputs = Vec::new();
    Verifier::new(pczt)
        .with_orchard::<String, _>(|bundle| {
            for (index, action) in bundle.actions().iter().enumerate() {
                action
                    .output()
                    .verify_note_commitment(action.spend())
                    .map_err(pczt::roles::verifier::OrchardError::Verify)?;
                let spend_value = action
                    .spend()
                    .value()
                    .ok_or_else(|| pczt::roles::verifier::OrchardError::Custom("value".into()))?
                    .inner();
                if spend_value > 0 {
                    action
                        .spend()
                        .verify_nullifier(Some(&account.orchard_fvk))
                        .map_err(pczt::roles::verifier::OrchardError::Verify)?;
                    action
                        .spend()
                        .verify_rk(Some(&account.orchard_fvk))
                        .map_err(pczt::roles::verifier::OrchardError::Verify)?;
                    let recipient = action.spend().recipient().ok_or_else(|| {
                        pczt::roles::verifier::OrchardError::Custom("recipient".into())
                    })?;
                    let rho = action
                        .spend()
                        .rho()
                        .ok_or_else(|| pczt::roles::verifier::OrchardError::Custom("rho".into()))?;
                    let rseed = action.spend().rseed().ok_or_else(|| {
                        pczt::roles::verifier::OrchardError::Custom("rseed".into())
                    })?;
                    let note = Note::from_parts(
                        recipient,
                        NoteValue::from_raw(spend_value),
                        rho,
                        rseed,
                        *action.spend().note_version(),
                    )
                    .into_option()
                    .ok_or_else(|| pczt::roles::verifier::OrchardError::Custom("note".into()))?;
                    inputs.push(InputFact {
                        pool: PoolId::Orchard,
                        action: index as u32,
                        value: spend_value,
                        nullifier: action.spend().nullifier().to_bytes(),
                        recipient: recipient.to_raw_address_bytes(),
                        rho: rho.to_bytes(),
                        rseed: *rseed.as_bytes(),
                        commitment: ExtractedNoteCommitment::from(note.commitment()).to_bytes(),
                    });
                }

                let output_value = action
                    .output()
                    .value()
                    .ok_or_else(|| pczt::roles::verifier::OrchardError::Custom("value".into()))?
                    .inner();
                if output_value > 0 {
                    let recipient = action.output().recipient().ok_or_else(|| {
                        pczt::roles::verifier::OrchardError::Custom("recipient".into())
                    })?;
                    let rseed = action.output().rseed().ok_or_else(|| {
                        pczt::roles::verifier::OrchardError::Custom("rseed".into())
                    })?;
                    let rho =
                        orchard::note::Rho::from_bytes(&action.spend().nullifier().to_bytes())
                            .into_option()
                            .ok_or_else(|| {
                                pczt::roles::verifier::OrchardError::Custom("rho".into())
                            })?;
                    let note = Note::from_parts(
                        recipient,
                        NoteValue::from_raw(output_value),
                        rho,
                        rseed,
                        *action.output().note_version(),
                    )
                    .into_option()
                    .ok_or_else(|| pczt::roles::verifier::OrchardError::Custom("note".into()))?;
                    let commitment = ExtractedNoteCommitment::from(note.commitment()).to_bytes();
                    if commitment != action.output().cmx().to_bytes() {
                        return Err(pczt::roles::verifier::OrchardError::Custom(
                            "commitment".into(),
                        ));
                    }
                    outputs.push(OutputFact {
                        pool: PoolId::Orchard,
                        action: index as u32,
                        value: output_value,
                        nullifier: note.nullifier(&account.orchard_fvk).to_bytes(),
                        recipient: recipient.to_raw_address_bytes(),
                        rho: rho.to_bytes(),
                        rseed: *rseed.as_bytes(),
                        commitment,
                    });
                }
            }
            Ok(())
        })
        .map_err(|error| ProjectionError::ForeignOrMalformedSpend(format!("{error:?}")))?;
    Ok(ProjectedNode {
        candidate,
        effecting_txid,
        inputs,
        outputs,
    })
}

fn same_note(output: &OutputFact, input: &InputFact) -> bool {
    output.pool == input.pool
        && output.value == input.value
        && output.nullifier == input.nullifier
        && output.recipient == input.recipient
        && output.rho == input.rho
        && output.rseed == input.rseed
        && output.commitment == input.commitment
}

fn hash_link(
    parent: &ProjectedNode,
    output: &OutputFact,
    child: usize,
    input: &InputFact,
) -> [u8; 32] {
    let mut hash = Sha256::new();
    hash.update(LINK_DOMAIN);
    hash.update([output.pool as u8]);
    hash.update(parent.effecting_txid);
    hash.update(output.action.to_be_bytes());
    hash.update((child as u32).to_be_bytes());
    hash.update(input.action.to_be_bytes());
    hash.update(input.value.to_be_bytes());
    hash.update(input.recipient);
    hash.update(input.commitment);
    hash.update(input.nullifier);
    hash.finalize().into()
}

fn project_graph(graph_name: &str) -> Result<OperationProjection, ProjectionError> {
    let custody = SyntheticProtectedAccount::open();
    let candidates = load_candidates(graph_name)?;
    let nodes = candidates
        .into_iter()
        .map(|candidate| project_node(candidate, custody.context()))
        .collect::<Result<Vec<_>, _>>()?;
    assemble_projection(nodes)
}

fn assemble_projection(
    mut nodes: Vec<ProjectedNode>,
) -> Result<OperationProjection, ProjectionError> {
    validate_coordinate_order(&nodes)?;

    let stage_count = nodes
        .iter()
        .take_while(|node| matches!(node.candidate.coordinate, NodeCoordinate::Stage { .. }))
        .count();
    let mut edges = Vec::new();
    let mut roots = Vec::new();
    let mut consumed = BTreeSet::new();
    for child_index in 0..nodes.len() {
        let expects_internal = match nodes[child_index].candidate.coordinate {
            NodeCoordinate::Stage { depth, .. } => depth > 0,
            NodeCoordinate::ScheduledPart { .. } => stage_count > 0,
        };
        for input in &nodes[child_index].inputs {
            let matches = nodes[..child_index]
                .iter()
                .enumerate()
                .filter(|(parent_index, _)| *parent_index < stage_count)
                .flat_map(|(parent_index, parent)| {
                    parent
                        .outputs
                        .iter()
                        .filter(move |output| same_note(output, input))
                        .map(move |output| (parent_index, output))
                })
                .collect::<Vec<_>>();
            if matches.is_empty() {
                if expects_internal {
                    return Err(ProjectionError::MissingInternalEdge(
                        nodes[child_index].candidate.fixture.clone(),
                    ));
                }
                roots.push(ExternalOwnedRoot {
                    pool: input.pool,
                    node: child_index,
                    action: input.action,
                    value: input.value,
                    note_commitment: input.commitment,
                    nullifier: input.nullifier,
                });
                continue;
            }
            if matches.len() != 1 {
                return Err(ProjectionError::DuplicateInternalOutput);
            }
            let (parent_index, output) = matches[0];
            if !consumed.insert((parent_index, output.action)) {
                return Err(ProjectionError::DuplicateInternalOutput);
            }
            if let (Some(txid), Some(action)) = (
                nodes[child_index].candidate.claimed_parent_txid,
                nodes[child_index].candidate.claimed_parent_output,
            ) {
                let effect = nodes[parent_index].effecting_txid;
                if !(txid == effect || txid.into_iter().rev().eq(effect)) || action != output.action
                {
                    return Err(ProjectionError::ParentClaimMismatch(
                        nodes[child_index].candidate.fixture.clone(),
                    ));
                }
            }
            edges.push(InternalEdge {
                pool: input.pool,
                parent: parent_index,
                parent_action: output.action,
                child: child_index,
                child_action: input.action,
                value: input.value,
                receiver: input.recipient,
                note_commitment: input.commitment,
                nullifier: input.nullifier,
                spend_link: hash_link(&nodes[parent_index], output, child_index, input),
            });
        }
    }
    let digest = hash_operation(&nodes, &edges, &roots);
    // Do not retain mutable ordering after the operation digest is calculated.
    nodes.shrink_to_fit();
    Ok(OperationProjection {
        nodes,
        edges,
        roots,
        digest,
    })
}

fn validate_coordinate_order(nodes: &[ProjectedNode]) -> Result<(), ProjectionError> {
    let mut next_stage = 0;
    let mut next_part = 0;
    let mut saw_part = false;
    for node in nodes {
        match node.candidate.coordinate {
            NodeCoordinate::Stage { stage, .. } if !saw_part && stage == next_stage => {
                next_stage += 1;
            }
            NodeCoordinate::ScheduledPart { part } if part == next_part => {
                saw_part = true;
                next_part += 1;
            }
            _ => return Err(ProjectionError::CoordinateOrder),
        }
    }
    Ok(())
}

fn hash_operation(
    nodes: &[ProjectedNode],
    edges: &[InternalEdge],
    roots: &[ExternalOwnedRoot],
) -> [u8; 32] {
    let mut hash = Sha256::new();
    hash.update(OPERATION_DOMAIN);
    hash.update((nodes.len() as u32).to_be_bytes());
    for node in nodes {
        match node.candidate.coordinate {
            NodeCoordinate::Stage { stage, depth } => {
                hash.update([1]);
                hash.update(stage.to_be_bytes());
                hash.update(depth.to_be_bytes());
            }
            NodeCoordinate::ScheduledPart { part } => {
                hash.update([2]);
                hash.update(part.to_be_bytes());
            }
        }
        hash.update(node.candidate.scheduled_height.to_be_bytes());
        hash.update(node.candidate.target_height.to_be_bytes());
        hash.update(node.effecting_txid);
    }
    hash.update((edges.len() as u32).to_be_bytes());
    for edge in edges {
        hash.update(edge.spend_link);
    }
    hash.update((roots.len() as u32).to_be_bytes());
    for root in roots {
        hash.update((root.node as u32).to_be_bytes());
        hash.update([root.pool as u8]);
        hash.update(root.action.to_be_bytes());
        hash.update(root.value.to_be_bytes());
        hash.update(root.note_commitment);
        hash.update(root.nullifier);
    }
    hash.finalize().into()
}

#[test]
fn projects_all_four_actual_producer_graphs_from_pczt_facts() {
    let cases = [
        ("preparation-direct-canonical-graph.json", 1, 0),
        ("preparation-consolidation-graph.json", 3, 2),
        ("preparation-fanout-graph.json", 15, 14),
        ("preparation-multi-stage-graph.json", 61, 60),
    ];
    for (graph, expected_nodes, expected_edges) in cases {
        let projection = project_graph(graph).unwrap_or_else(|error| panic!("{graph}: {error:?}"));
        assert_eq!(projection.nodes.len(), expected_nodes, "{graph}");
        assert_eq!(projection.edges.len(), expected_edges, "{graph}");
        assert!(!projection.roots.is_empty(), "{graph}");
        assert_ne!(projection.digest, [0; 32], "{graph}");
    }
}

#[test]
fn rejects_missing_duplicate_reordered_and_mutated_authority_facts() {
    let baseline = project_graph("preparation-fanout-graph.json").unwrap();

    let mut missing = baseline.nodes.clone();
    missing[0].outputs.remove(0);
    assert!(reproject_nodes(missing).is_err());

    let mut duplicate = baseline.nodes.clone();
    let repeated_output = duplicate[0].outputs[0].clone();
    duplicate[0].outputs.push(repeated_output);
    assert_eq!(
        reproject_nodes(duplicate),
        Err(ProjectionError::DuplicateInternalOutput)
    );

    let mut reordered = baseline.nodes.clone();
    reordered.swap(1, 2);
    assert_eq!(
        reproject_nodes(reordered),
        Err(ProjectionError::CoordinateOrder)
    );

    let mut schedule_mutation = baseline.nodes.clone();
    schedule_mutation[1].candidate.scheduled_height += 1;
    let changed = reproject_nodes(schedule_mutation).unwrap();
    assert_ne!(changed.digest, baseline.digest);

    let mut parent_mutation = baseline.nodes.clone();
    parent_mutation[1].candidate.claimed_parent_output = Some(u32::MAX);
    assert!(matches!(
        reproject_nodes(parent_mutation),
        Err(ProjectionError::ParentClaimMismatch(_))
    ));

    let mut value_mutation = baseline.nodes.clone();
    value_mutation[1].inputs[0].value += 1;
    assert!(matches!(
        reproject_nodes(value_mutation),
        Err(ProjectionError::MissingInternalEdge(_))
    ));
}

fn reproject_nodes(nodes: Vec<ProjectedNode>) -> Result<OperationProjection, ProjectionError> {
    assemble_projection(nodes)
}
