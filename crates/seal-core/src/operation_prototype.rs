//! Test-only protected validation of producer migration graphs.
//!
//! This is evidence for a future atomic operation contract. It is deliberately
//! not an admission API and does not enable dependent signing in production.

use std::{
    collections::{BTreeMap, BTreeSet},
    fs,
    path::Path,
};

use orchard::{Note, keys::Scope, note::ExtractedNoteCommitment, value::NoteValue};
use pczt::{Pczt, roles::verifier::Verifier};
use seal_protocol::{PoolId, RequestId};
use serde_json::Value;
use sha2::{Digest as _, Sha256};

use crate::{
    AccountContext, NetworkId,
    spend_v2::{ReviewPoolV2, SignatureLocationV2, SpendPolicyV2, SpendScopeV2, validate_spend_v2},
    transaction_effect_hash,
};

const FIXTURE_SEED: [u8; 32] = [0; 32];
const NODE_DOMAIN: &[u8] = b"zcash-offline-signer/whole-operation-node/test-v1";
const LINK_DOMAIN: &[u8] = b"zcash-offline-signer/whole-operation-link/test-v1";
const OPERATION_DOMAIN: &[u8] = b"zcash-offline-signer/whole-operation-review/test-v1";

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
enum NodeCoordinate {
    Stage { stage: u32, depth: u32 },
    ScheduledPart { part: u32 },
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct CandidateNode {
    fixture: String,
    /// Fixture coordinates remain diagnostic provenance only.
    coordinate: NodeCoordinate,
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
    counted_external_payment: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct ProjectedNode {
    candidate: CandidateNode,
    node_id: [u8; 32],
    role: NodeRole,
    effecting_txid: [u8; 32],
    shielded_sighash: [u8; 32],
    required: Vec<SignatureLocationV2>,
    required_inputs: Vec<(ReviewPoolV2, u32, [u8; 32])>,
    inputs: Vec<InputFact>,
    outputs: Vec<OutputFact>,
    fee_zat: u64,
    external_payment_zat: u64,
    orchard_output_zat: u64,
    ironwood_output_zat: u64,
    other_output_zat: u64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum NodeRole {
    Preparation,
    MigrationChild,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct InternalEdge {
    pool: PoolId,
    parent: [u8; 32],
    parent_action: u32,
    child: [u8; 32],
    child_action: u32,
    value: u64,
    receiver: [u8; 43],
    note_commitment: [u8; 32],
    nullifier: [u8; 32],
    spend_link: [u8; 32],
    parent_counted_external_payment: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct ExternalOwnedRoot {
    pool: PoolId,
    node: [u8; 32],
    action: u32,
    value: u64,
    receiver: [u8; 43],
    note_commitment: [u8; 32],
    nullifier: [u8; 32],
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct GraphNodeReview {
    node_id: [u8; 32],
    role: NodeRole,
    topological_depth: u32,
    effect_hash: [u8; 32],
    shielded_sighash: [u8; 32],
    required: Vec<SignatureLocationV2>,
    fee_zat: u64,
    external_payment_zat: u64,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct DeferredSelector {
    node: [u8; 32],
    pool: ReviewPoolV2,
    action_index: u32,
    nullifier: [u8; 32],
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct GraphTotals {
    required_signatures: u32,
    fee_zat: u64,
    external_payment_zat: u64,
    internal_edge_zat: u64,
    external_root_zat: u64,
    terminal_orchard_output_zat: u64,
    terminal_ironwood_output_zat: u64,
    terminal_other_output_zat: u64,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct ScheduleUnvalidated {
    missing: [&'static str; 4],
}

struct CanonicalTopology {
    order: Vec<[u8; 32]>,
    depth: BTreeMap<[u8; 32], u32>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct OperationProjection {
    network: NetworkId,
    account_commitment: [u8; 32],
    nodes: Vec<GraphNodeReview>,
    edges: Vec<InternalEdge>,
    roots: Vec<ExternalOwnedRoot>,
    deferred_selectors: Vec<DeferredSelector>,
    totals: GraphTotals,
    digest: [u8; 32],
    schedule: ScheduleUnvalidated,
}

#[derive(Debug, PartialEq, Eq)]
enum ProjectionError {
    Fixture(String),
    InvalidPczt(String),
    ForeignOrMalformedSpend(String),
    AmbiguousInternalEdge,
    DuplicateInternalOutput,
    DuplicateNode,
    Cycle,
    OrphanNode,
    InvalidRole,
    Overflow,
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
    let request = seal_protocol::SigningRequest::new(
        RequestId::new([0x42; 32]),
        NetworkId::Testnet,
        account.account_commitment(),
        bytes.clone(),
    )
    .map_err(|error| ProjectionError::InvalidPczt(error.to_string()))?;
    // Single scope invokes the complete existing ownership, commitment, fee,
    // effect and signature-set validator, but grants no dependent authority.
    // This test-only layer derives dependency facts and remains explicitly
    // schedule-unvalidated.
    let validated = validate_spend_v2(
        SpendPolicyV2::provisional(NetworkId::Testnet),
        &request,
        account,
        SpendScopeV2::Single,
    )
    .map_err(|error| ProjectionError::ForeignOrMalformedSpend(error.to_string()))?;
    let review = validated.review();
    let orchard_output_zat = review
        .pool_balances
        .iter()
        .find(|balance| balance.pool == ReviewPoolV2::Orchard)
        .ok_or(ProjectionError::InvalidRole)?
        .output_zat;
    let ironwood_output_zat = review
        .pool_balances
        .iter()
        .find(|balance| balance.pool == ReviewPoolV2::Ironwood)
        .ok_or(ProjectionError::InvalidRole)?
        .output_zat;
    let other_output_zat = review
        .pool_balances
        .iter()
        .filter(|balance| {
            matches!(
                balance.pool,
                ReviewPoolV2::Transparent | ReviewPoolV2::Sapling
            )
        })
        .try_fold(0u64, |total, balance| total.checked_add(balance.output_zat))
        .ok_or(ProjectionError::Overflow)?;
    let role = if review
        .outputs
        .iter()
        .any(|output| output.pool == ReviewPoolV2::Ironwood && output.amount_zat > 0)
    {
        NodeRole::MigrationChild
    } else {
        NodeRole::Preparation
    };
    let shielded_sighash = *validated.shielded_sighash();
    let required = validated.required_signatures().to_vec();
    let required_inputs = review
        .inputs
        .iter()
        .filter(|input| input.authorization == crate::spend_v2::InputAuthorizationV2::Required)
        .map(|input| (input.pool, input.action_index, input.nullifier))
        .collect();
    let mut pczt =
        Pczt::parse(&bytes).map_err(|error| ProjectionError::InvalidPczt(format!("{error:?}")))?;
    pczt.resolve_fields()
        .map_err(|error| ProjectionError::InvalidPczt(format!("{error:?}")))?;
    let effecting_txid = transaction_effect_hash(pczt.clone())
        .map_err(|error| ProjectionError::InvalidPczt(error.to_string()))?;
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
                        counted_external_payment: matches!(
                            account.orchard_fvk.scope_for_address(&recipient),
                            Some(Scope::External)
                        ),
                    });
                }
            }
            Ok(())
        })
        .map_err(|error| ProjectionError::ForeignOrMalformedSpend(format!("{error:?}")))?;
    Ok(ProjectedNode {
        candidate,
        node_id: hash_node(effecting_txid, shielded_sighash, &required),
        role,
        effecting_txid,
        shielded_sighash,
        required,
        required_inputs,
        inputs,
        outputs,
        fee_zat: review.fee_zat,
        external_payment_zat: review.external_payment_zat,
        orchard_output_zat,
        ironwood_output_zat,
        other_output_zat,
    })
}

fn hash_node(
    effect_hash: [u8; 32],
    shielded_sighash: [u8; 32],
    required: &[SignatureLocationV2],
) -> [u8; 32] {
    let mut hash = Sha256::new();
    hash.update(NODE_DOMAIN);
    hash.update(effect_hash);
    hash.update(shielded_sighash);
    hash.update((required.len() as u32).to_be_bytes());
    for location in required {
        hash.update([location.pool as u8]);
        hash.update(location.action_index.to_be_bytes());
    }
    hash.finalize().into()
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
    parent: [u8; 32],
    output: &OutputFact,
    child: [u8; 32],
    input: &InputFact,
) -> [u8; 32] {
    let mut hash = Sha256::new();
    hash.update(LINK_DOMAIN);
    hash.update([output.pool as u8]);
    hash.update(parent);
    hash.update(output.action.to_be_bytes());
    hash.update(child);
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
    assemble_projection(nodes, custody.context())
}

fn assemble_projection(
    nodes: Vec<ProjectedNode>,
    account: &AccountContext,
) -> Result<OperationProjection, ProjectionError> {
    let mut unique_nodes = BTreeSet::new();
    if nodes.iter().any(|node| !unique_nodes.insert(node.node_id)) {
        return Err(ProjectionError::DuplicateNode);
    }
    let mut edges = Vec::new();
    let mut roots = Vec::new();
    let mut consumed = BTreeSet::new();
    for child_index in 0..nodes.len() {
        for input in &nodes[child_index].inputs {
            let matches = nodes
                .iter()
                .enumerate()
                .filter(|(parent_index, _)| *parent_index != child_index)
                .flat_map(|(parent_index, parent)| {
                    parent
                        .outputs
                        .iter()
                        .filter(move |output| same_note(output, input))
                        .map(move |output| (parent_index, output))
                })
                .collect::<Vec<_>>();
            if matches.is_empty() {
                roots.push(ExternalOwnedRoot {
                    pool: input.pool,
                    node: nodes[child_index].node_id,
                    action: input.action,
                    value: input.value,
                    receiver: input.recipient,
                    note_commitment: input.commitment,
                    nullifier: input.nullifier,
                });
                continue;
            }
            if matches.len() != 1 {
                return Err(ProjectionError::AmbiguousInternalEdge);
            }
            let (parent_index, output) = matches[0];
            if !consumed.insert((nodes[parent_index].node_id, output.action)) {
                return Err(ProjectionError::DuplicateInternalOutput);
            }
            edges.push(InternalEdge {
                pool: input.pool,
                parent: nodes[parent_index].node_id,
                parent_action: output.action,
                child: nodes[child_index].node_id,
                child_action: input.action,
                value: input.value,
                receiver: input.recipient,
                note_commitment: input.commitment,
                nullifier: input.nullifier,
                spend_link: hash_link(
                    nodes[parent_index].node_id,
                    output,
                    nodes[child_index].node_id,
                    input,
                ),
                parent_counted_external_payment: output.counted_external_payment,
            });
        }
    }

    let topology = canonical_topological_order(&nodes, &edges)?;
    reject_orphans(&nodes, &edges)?;
    edges.sort_by_key(|edge| {
        (
            edge.parent,
            edge.parent_action,
            edge.child,
            edge.child_action,
        )
    });
    roots.sort_by_key(|root| (root.node, root.pool as u8, root.action));
    let by_id = nodes
        .iter()
        .map(|node| (node.node_id, node))
        .collect::<BTreeMap<_, _>>();
    let incoming = edges.iter().map(|edge| edge.child).collect::<BTreeSet<_>>();
    let mut deferred_selectors = Vec::new();
    for node_id in &topology.order {
        let node = by_id[node_id];
        if node.role == NodeRole::MigrationChild || incoming.contains(node_id) {
            for location in &node.required {
                let input = node
                    .required_inputs
                    .iter()
                    .find(|(pool, action, _)| {
                        *pool == location.pool && *action == location.action_index
                    })
                    .ok_or(ProjectionError::InvalidRole)?;
                deferred_selectors.push(DeferredSelector {
                    node: *node_id,
                    pool: location.pool,
                    action_index: location.action_index,
                    nullifier: input.2,
                });
            }
        }
    }
    deferred_selectors.sort_by_key(|selector| {
        (
            selector.node,
            selector.pool as u8,
            selector.action_index,
            selector.nullifier,
        )
    });
    let reviews = topology
        .order
        .iter()
        .map(|node_id| {
            let node = by_id[node_id];
            GraphNodeReview {
                node_id: *node_id,
                role: node.role,
                topological_depth: topology.depth[node_id],
                effect_hash: node.effecting_txid,
                shielded_sighash: node.shielded_sighash,
                required: node.required.clone(),
                fee_zat: node.fee_zat,
                external_payment_zat: node.external_payment_zat,
            }
        })
        .collect::<Vec<_>>();
    let gross_external_payment_zat =
        checked_sum(reviews.iter().map(|node| node.external_payment_zat))?;
    let internal_review_payment_zat = checked_sum(
        edges
            .iter()
            .filter(|edge| edge.parent_counted_external_payment)
            .map(|edge| edge.value),
    )?;
    let internal_edge_zat = checked_sum(edges.iter().map(|edge| edge.value))?;
    let gross_orchard_output_zat = checked_sum(nodes.iter().map(|node| node.orchard_output_zat))?;
    let external_root_zat = checked_sum(roots.iter().map(|root| root.value))?;
    let terminal_orchard_output_zat = gross_orchard_output_zat
        .checked_sub(internal_edge_zat)
        .ok_or(ProjectionError::Overflow)?;
    let terminal_ironwood_output_zat =
        checked_sum(nodes.iter().map(|node| node.ironwood_output_zat))?;
    let terminal_other_output_zat = checked_sum(nodes.iter().map(|node| node.other_output_zat))?;
    let fee_zat = checked_sum(reviews.iter().map(|node| node.fee_zat))?;
    let balanced = terminal_orchard_output_zat
        .checked_add(terminal_ironwood_output_zat)
        .and_then(|value| value.checked_add(terminal_other_output_zat))
        .and_then(|value| value.checked_add(fee_zat))
        .ok_or(ProjectionError::Overflow)?;
    if balanced != external_root_zat {
        return Err(ProjectionError::InvalidRole);
    }
    let totals = GraphTotals {
        required_signatures: reviews
            .iter()
            .try_fold(0u32, |total, node| {
                total.checked_add(u32::try_from(node.required.len()).ok()?)
            })
            .ok_or(ProjectionError::Overflow)?,
        fee_zat,
        external_payment_zat: gross_external_payment_zat
            .checked_sub(internal_review_payment_zat)
            .ok_or(ProjectionError::Overflow)?,
        internal_edge_zat,
        external_root_zat,
        terminal_orchard_output_zat,
        terminal_ironwood_output_zat,
        terminal_other_output_zat,
    };
    let account_commitment = *account.account_commitment().as_bytes();
    let digest = hash_operation(
        account.network(),
        account_commitment,
        &reviews,
        &edges,
        &roots,
        &deferred_selectors,
        &totals,
    );
    Ok(OperationProjection {
        network: account.network(),
        account_commitment,
        nodes: reviews,
        edges,
        roots,
        deferred_selectors,
        totals,
        digest,
        schedule: ScheduleUnvalidated {
            missing: [
                "schedule_origin_height",
                "execution_order",
                "part_index",
                "block_offset",
            ],
        },
    })
}

fn checked_sum(mut values: impl Iterator<Item = u64>) -> Result<u64, ProjectionError> {
    values
        .try_fold(0u64, |total, value| total.checked_add(value))
        .ok_or(ProjectionError::Overflow)
}

fn canonical_topological_order(
    nodes: &[ProjectedNode],
    edges: &[InternalEdge],
) -> Result<CanonicalTopology, ProjectionError> {
    let mut indegree = nodes
        .iter()
        .map(|node| (node.node_id, 0usize))
        .collect::<BTreeMap<_, _>>();
    let mut children = BTreeMap::<[u8; 32], Vec<[u8; 32]>>::new();
    for edge in edges {
        *indegree
            .get_mut(&edge.child)
            .ok_or(ProjectionError::Cycle)? += 1;
        children.entry(edge.parent).or_default().push(edge.child);
    }
    for child_ids in children.values_mut() {
        child_ids.sort_unstable();
    }
    let mut ready = indegree
        .iter()
        .filter_map(|(id, count)| (*count == 0).then_some(*id))
        .collect::<BTreeSet<_>>();
    let mut order = Vec::with_capacity(nodes.len());
    let mut depth = nodes
        .iter()
        .map(|node| (node.node_id, 0u32))
        .collect::<BTreeMap<_, _>>();
    while let Some(node_id) = ready.pop_first() {
        order.push(node_id);
        for child in children.get(&node_id).into_iter().flatten() {
            let next_depth = depth[&node_id]
                .checked_add(1)
                .ok_or(ProjectionError::Overflow)?;
            depth
                .entry(*child)
                .and_modify(|current| *current = (*current).max(next_depth));
            let count = indegree.get_mut(child).ok_or(ProjectionError::Cycle)?;
            *count -= 1;
            if *count == 0 {
                ready.insert(*child);
            }
        }
    }
    if order.len() != nodes.len() {
        return Err(ProjectionError::Cycle);
    }
    Ok(CanonicalTopology { order, depth })
}

fn reject_orphans(nodes: &[ProjectedNode], edges: &[InternalEdge]) -> Result<(), ProjectionError> {
    let mut reaches_migration = nodes
        .iter()
        .filter(|node| node.role == NodeRole::MigrationChild)
        .map(|node| node.node_id)
        .collect::<BTreeSet<_>>();
    let mut changed = true;
    while changed {
        changed = false;
        for edge in edges {
            if reaches_migration.contains(&edge.child) && reaches_migration.insert(edge.parent) {
                changed = true;
            }
        }
    }
    if reaches_migration.len() != nodes.len() {
        return Err(ProjectionError::OrphanNode);
    }
    Ok(())
}

fn hash_operation(
    network: NetworkId,
    account_commitment: [u8; 32],
    nodes: &[GraphNodeReview],
    edges: &[InternalEdge],
    roots: &[ExternalOwnedRoot],
    selectors: &[DeferredSelector],
    totals: &GraphTotals,
) -> [u8; 32] {
    let mut hash = Sha256::new();
    hash.update(OPERATION_DOMAIN);
    hash.update([network as u8]);
    hash.update(account_commitment);
    hash.update((nodes.len() as u32).to_be_bytes());
    hash.update(totals.required_signatures.to_be_bytes());
    hash.update(totals.fee_zat.to_be_bytes());
    hash.update(totals.external_payment_zat.to_be_bytes());
    hash.update(totals.internal_edge_zat.to_be_bytes());
    hash.update(totals.external_root_zat.to_be_bytes());
    hash.update(totals.terminal_orchard_output_zat.to_be_bytes());
    hash.update(totals.terminal_ironwood_output_zat.to_be_bytes());
    hash.update(totals.terminal_other_output_zat.to_be_bytes());
    for node in nodes {
        hash.update(node.node_id);
        hash.update([node.role as u8]);
        hash.update(node.topological_depth.to_be_bytes());
        hash.update(node.effect_hash);
        hash.update(node.shielded_sighash);
        hash.update(node.fee_zat.to_be_bytes());
        hash.update(node.external_payment_zat.to_be_bytes());
    }
    hash.update((edges.len() as u32).to_be_bytes());
    for edge in edges {
        hash.update(edge.spend_link);
    }
    hash.update((roots.len() as u32).to_be_bytes());
    for root in roots {
        hash.update(root.node);
        hash.update([root.pool as u8]);
        hash.update(root.action.to_be_bytes());
        hash.update(root.value.to_be_bytes());
        hash.update(root.receiver);
        hash.update(root.note_commitment);
        hash.update(root.nullifier);
    }
    hash.update((selectors.len() as u32).to_be_bytes());
    for selector in selectors {
        hash.update(selector.node);
        hash.update([selector.pool as u8]);
        hash.update(selector.action_index.to_be_bytes());
        hash.update(selector.nullifier);
    }
    hash.finalize().into()
}

#[test]
fn projects_all_four_actual_producer_graphs_from_pczt_facts() {
    let cases = [
        ("preparation-direct-canonical-graph.json", 1, 0, 1),
        ("preparation-consolidation-graph.json", 3, 2, 2),
        ("preparation-fanout-graph.json", 15, 14, 14),
        ("preparation-multi-stage-graph.json", 61, 60, 60),
    ];
    for (graph, expected_nodes, expected_edges, expected_deferred_nodes) in cases {
        let projection = project_graph(graph).unwrap_or_else(|error| panic!("{graph}: {error:?}"));
        assert_eq!(projection.nodes.len(), expected_nodes, "{graph}");
        assert_eq!(projection.edges.len(), expected_edges, "{graph}");
        assert!(!projection.roots.is_empty(), "{graph}");
        assert_eq!(
            projection
                .deferred_selectors
                .iter()
                .map(|selector| selector.node)
                .collect::<BTreeSet<_>>()
                .len(),
            expected_deferred_nodes,
            "{graph}"
        );
        assert_eq!(projection.schedule.missing.len(), 4, "{graph}");
        assert_ne!(projection.digest, [0; 32], "{graph}");
        if graph == "preparation-fanout-graph.json" {
            assert_eq!(
                projection.digest,
                [
                    0x38, 0x6f, 0x49, 0x2d, 0x60, 0xe7, 0x41, 0xe0, 0xbc, 0x3b, 0x29, 0x66, 0x56,
                    0x9a, 0xf7, 0x12, 0x24, 0xd7, 0x57, 0xc5, 0x28, 0x03, 0xdc, 0x40, 0x57, 0x28,
                    0x58, 0xe6, 0xc5, 0xa7, 0x3a, 0xf0,
                ],
                "protected aggregate review golden changed"
            );
        }
    }
}

#[test]
fn canonical_review_is_invariant_to_candidate_arrival_order() {
    let custody = SyntheticProtectedAccount::open();
    for graph in [
        "preparation-direct-canonical-graph.json",
        "preparation-consolidation-graph.json",
        "preparation-fanout-graph.json",
        "preparation-multi-stage-graph.json",
    ] {
        let nodes = projected_nodes(graph, custody.context());
        let baseline = assemble_projection(nodes.clone(), custody.context()).unwrap();
        let mut reversed = nodes;
        reversed.reverse();
        assert_eq!(
            assemble_projection(reversed, custody.context()).unwrap(),
            baseline,
            "{graph}"
        );
    }
}

#[test]
fn rejects_ambiguous_consumption_cycles_orphans_and_foreign_custody() {
    let custody = SyntheticProtectedAccount::open();
    let nodes = projected_nodes("preparation-consolidation-graph.json", custody.context());

    let mut ambiguous = nodes.clone();
    let repeated_output = ambiguous[0].outputs[0].clone();
    ambiguous[0].outputs.push(repeated_output);
    assert_eq!(
        assemble_projection(ambiguous, custody.context()),
        Err(ProjectionError::AmbiguousInternalEdge)
    );

    let mut duplicate_consumption = nodes.clone();
    duplicate_consumption[2].inputs[0] = duplicate_consumption[1].inputs[0].clone();
    assert_eq!(
        assemble_projection(duplicate_consumption, custody.context()),
        Err(ProjectionError::DuplicateInternalOutput)
    );

    let mut cycle = nodes.clone();
    let root_input = cycle[0].inputs[0].clone();
    cycle[2].outputs.push(OutputFact {
        pool: root_input.pool,
        action: 99,
        value: root_input.value,
        nullifier: root_input.nullifier,
        recipient: root_input.recipient,
        rho: root_input.rho,
        rseed: root_input.rseed,
        commitment: root_input.commitment,
        counted_external_payment: true,
    });
    assert_eq!(
        assemble_projection(cycle, custody.context()),
        Err(ProjectionError::Cycle)
    );

    let mut orphan = nodes;
    orphan[0].outputs.clear();
    assert_eq!(
        assemble_projection(orphan, custody.context()),
        Err(ProjectionError::OrphanNode)
    );

    let foreign = AccountContext::from_synthetic_seed(NetworkId::Testnet, &[7; 32]).unwrap();
    let candidate = load_candidates("preparation-direct-canonical-graph.json")
        .unwrap()
        .remove(0);
    assert!(matches!(
        project_node(candidate, &foreign),
        Err(ProjectionError::ForeignOrMalformedSpend(_))
    ));
}

#[test]
fn immutable_review_binds_node_identity_and_checked_totals() {
    let custody = SyntheticProtectedAccount::open();
    let baseline = project_graph("preparation-fanout-graph.json").unwrap();
    let mut nodes = projected_nodes("preparation-fanout-graph.json", custody.context());
    nodes[0].effecting_txid[0] ^= 1;
    nodes[0].node_id = hash_node(
        nodes[0].effecting_txid,
        nodes[0].shielded_sighash,
        &nodes[0].required,
    );
    assert_ne!(
        assemble_projection(nodes, custody.context())
            .unwrap()
            .digest,
        baseline.digest
    );

    let mut nodes = projected_nodes("preparation-fanout-graph.json", custody.context());
    nodes[0].shielded_sighash[0] ^= 1;
    nodes[0].node_id = hash_node(
        nodes[0].effecting_txid,
        nodes[0].shielded_sighash,
        &nodes[0].required,
    );
    assert_ne!(
        assemble_projection(nodes, custody.context())
            .unwrap()
            .digest,
        baseline.digest
    );

    let mut nodes = projected_nodes("preparation-fanout-graph.json", custody.context());
    nodes[0].required[0].action_index ^= 1;
    nodes[0].node_id = hash_node(
        nodes[0].effecting_txid,
        nodes[0].shielded_sighash,
        &nodes[0].required,
    );
    assert_ne!(
        assemble_projection(nodes, custody.context())
            .unwrap()
            .digest,
        baseline.digest
    );

    let mut nodes = projected_nodes("preparation-fanout-graph.json", custody.context());
    nodes[0].fee_zat += 1;
    assert_eq!(
        assemble_projection(nodes, custody.context()),
        Err(ProjectionError::InvalidRole)
    );
}

#[test]
fn rejects_note_and_role_mutations_that_break_the_exact_graph() {
    let custody = SyntheticProtectedAccount::open();
    let nodes = projected_nodes("preparation-consolidation-graph.json", custody.context());

    let mut value = nodes.clone();
    value[1].inputs[0].value += 1;
    assert_eq!(
        assemble_projection(value, custody.context()),
        Err(ProjectionError::OrphanNode)
    );

    let mut commitment = nodes.clone();
    commitment[1].inputs[0].commitment[0] ^= 1;
    assert_eq!(
        assemble_projection(commitment, custody.context()),
        Err(ProjectionError::OrphanNode)
    );

    let mut role = nodes;
    role[2].role = NodeRole::Preparation;
    assert_eq!(
        assemble_projection(role, custody.context()),
        Err(ProjectionError::OrphanNode)
    );
}

fn projected_nodes(graph: &str, account: &AccountContext) -> Vec<ProjectedNode> {
    load_candidates(graph)
        .unwrap()
        .into_iter()
        .map(|candidate| project_node(candidate, account))
        .collect::<Result<Vec<_>, _>>()
        .unwrap()
}
