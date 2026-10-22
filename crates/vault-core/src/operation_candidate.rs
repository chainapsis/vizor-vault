//! Test-only bounded candidate format for a future whole-operation contract.
//!
//! This module deliberately has no production export. Its provisional node
//! identity commits to raw PCZT bytes for keyless capture and canonicalization;
//! it does not establish account ownership or replace the protected review
//! digest computed by a later validation stage.

use std::{
    collections::BTreeSet,
    fs,
    mem::size_of,
    path::{Path, PathBuf},
};

use pczt::Pczt;
use serde_json::Value;
use sha2::{Digest as _, Sha256};
use thiserror::Error;
use vault_protocol::{MAX_MONEY_ZAT, NetworkId};

const MAGIC: &[u8; 4] = b"VOPC";
const TEST_FORMAT_VERSION: u8 = 1;
const NODE_ID_DOMAIN: &[u8] = b"zcash-offline-signer/whole-operation-candidate-node/test-v1";
const CANDIDATE_DOMAIN: &[u8] = b"zcash-offline-signer/whole-operation-candidate/test-v1";

const PROVISIONAL_MAX_ENCODED_BYTES: usize = 384 * 1024;
const PROVISIONAL_MAX_NODE_BYTES: usize = 64 * 1024;
const PROVISIONAL_MAX_AGGREGATE_NODE_BYTES: usize = 256 * 1024;
const PROVISIONAL_MAX_DECODER_ALLOCATION_BYTES: usize = 320 * 1024;
const PROVISIONAL_MAX_NODES: usize = 96;
const PROVISIONAL_MAX_SCHEDULE_ENTRIES: usize = 96;
const PROVISIONAL_MAX_ACTIONS_PER_NODE: usize = 64;
const PROVISIONAL_MAX_AGGREGATE_ACTIONS: usize = 4_096;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct CandidatePolicy {
    max_encoded_bytes: usize,
    max_node_bytes: usize,
    max_aggregate_node_bytes: usize,
    max_decoder_allocation_bytes: usize,
    max_nodes: usize,
    max_schedule_entries: usize,
    max_actions_per_node: usize,
    max_aggregate_actions: usize,
}

impl CandidatePolicy {
    fn fixture_evidence() -> Self {
        Self {
            max_encoded_bytes: PROVISIONAL_MAX_ENCODED_BYTES,
            max_node_bytes: PROVISIONAL_MAX_NODE_BYTES,
            max_aggregate_node_bytes: PROVISIONAL_MAX_AGGREGATE_NODE_BYTES,
            max_decoder_allocation_bytes: PROVISIONAL_MAX_DECODER_ALLOCATION_BYTES,
            max_nodes: PROVISIONAL_MAX_NODES,
            max_schedule_entries: PROVISIONAL_MAX_SCHEDULE_ENTRIES,
            max_actions_per_node: PROVISIONAL_MAX_ACTIONS_PER_NODE,
            max_aggregate_actions: PROVISIONAL_MAX_AGGREGATE_ACTIONS,
        }
    }

    fn validate(self) -> Result<(), CandidateError> {
        if self.max_encoded_bytes == 0 || self.max_encoded_bytes > PROVISIONAL_MAX_ENCODED_BYTES {
            return Err(CandidateError::InvalidPolicy("max_encoded_bytes"));
        }
        if self.max_node_bytes == 0 || self.max_node_bytes > PROVISIONAL_MAX_NODE_BYTES {
            return Err(CandidateError::InvalidPolicy("max_node_bytes"));
        }
        if self.max_aggregate_node_bytes < self.max_node_bytes
            || self.max_aggregate_node_bytes > PROVISIONAL_MAX_AGGREGATE_NODE_BYTES
        {
            return Err(CandidateError::InvalidPolicy("max_aggregate_node_bytes"));
        }
        if self.max_decoder_allocation_bytes < self.max_aggregate_node_bytes
            || self.max_decoder_allocation_bytes > PROVISIONAL_MAX_DECODER_ALLOCATION_BYTES
        {
            return Err(CandidateError::InvalidPolicy(
                "max_decoder_allocation_bytes",
            ));
        }
        if self.max_nodes == 0 || self.max_nodes > PROVISIONAL_MAX_NODES {
            return Err(CandidateError::InvalidPolicy("max_nodes"));
        }
        if self.max_schedule_entries > PROVISIONAL_MAX_SCHEDULE_ENTRIES {
            return Err(CandidateError::InvalidPolicy("max_schedule_entries"));
        }
        if self.max_actions_per_node == 0
            || self.max_actions_per_node > PROVISIONAL_MAX_ACTIONS_PER_NODE
        {
            return Err(CandidateError::InvalidPolicy("max_actions_per_node"));
        }
        if self.max_aggregate_actions < self.max_actions_per_node
            || self.max_aggregate_actions > PROVISIONAL_MAX_AGGREGATE_ACTIONS
        {
            return Err(CandidateError::InvalidPolicy("max_aggregate_actions"));
        }
        Ok(())
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(super) struct CandidateNode {
    pub(super) provisional_identity: [u8; 32],
    pub(super) pczt: Vec<u8>,
    pub(super) action_count: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(super) struct ScheduleEntry {
    pub(super) part_index: u32,
    pub(super) child_provisional_identity: [u8; 32],
    pub(super) value_zat: u64,
    pub(super) block_offset: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(super) struct ResourceUsage {
    pub(super) encoded_bytes: usize,
    pub(super) aggregate_node_bytes: usize,
    pub(super) decoder_allocation_bytes: usize,
    pub(super) node_count: usize,
    pub(super) schedule_entry_count: usize,
    pub(super) aggregate_actions: usize,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(super) struct KeylessOperationCandidate {
    pub(super) network: NetworkId,
    pub(super) correlation_id: [u8; 32],
    pub(super) schedule_origin_height: u32,
    /// Sorted only by the provisional raw-byte identity.
    pub(super) nodes: Vec<CandidateNode>,
    /// Preserved in producer execution order, including equal-offset entries.
    pub(super) schedule: Vec<ScheduleEntry>,
    pub(super) candidate_digest: [u8; 32],
    pub(super) resources: ResourceUsage,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct FixtureScheduleEntry {
    pub(super) part_index: u32,
    pub(super) local_child_pczt_index: usize,
    pub(super) value_zat: u64,
    pub(super) block_offset: u32,
}

#[derive(Debug, Error, PartialEq, Eq)]
pub(super) enum CandidateError {
    #[error("invalid candidate policy: {0}")]
    InvalidPolicy(&'static str),
    #[error("candidate encoding is truncated")]
    Truncated,
    #[error("candidate encoding has trailing bytes")]
    TrailingBytes,
    #[error("candidate magic or version is unsupported")]
    UnsupportedFormat,
    #[error("candidate network is unsupported")]
    UnsupportedNetwork,
    #[error("candidate exceeds its encoded byte limit")]
    EncodedBytes,
    #[error("candidate node count exceeds policy")]
    NodeCount,
    #[error("candidate schedule count exceeds policy")]
    ScheduleCount,
    #[error("candidate node exceeds its byte limit")]
    NodeBytes,
    #[error("candidate aggregate node bytes exceed policy")]
    AggregateNodeBytes,
    #[error("candidate decoder allocation exceeds policy")]
    DecoderAllocation,
    #[error("candidate node is not a PCZT")]
    InvalidPczt,
    #[error("candidate node action count exceeds policy")]
    NodeActions,
    #[error("candidate aggregate action count exceeds policy")]
    AggregateActions,
    #[error("candidate contains a duplicate node")]
    DuplicateNode,
    #[error("schedule part indexes are not complete and unique")]
    SchedulePartIndex,
    #[error("schedule child identity is missing, duplicated, or foreign")]
    ScheduleChildIdentity,
    #[error("schedule value is invalid")]
    ScheduleValue,
    #[error("schedule execution offsets are not ordered")]
    ScheduleOrder,
    #[error("schedule height arithmetic overflowed")]
    ScheduleHeightOverflow,
    #[error("candidate arithmetic overflowed")]
    ArithmeticOverflow,
    #[error("decoded candidate fields no longer match their bounded encoding")]
    CandidateIntegrity,
    #[error("fixture evidence is malformed: {0}")]
    Fixture(String),
}

struct Reader<'a> {
    bytes: &'a [u8],
    offset: usize,
}

impl<'a> Reader<'a> {
    fn new(bytes: &'a [u8]) -> Self {
        Self { bytes, offset: 0 }
    }

    fn exact<const N: usize>(&mut self) -> Result<[u8; N], CandidateError> {
        let end = self
            .offset
            .checked_add(N)
            .ok_or(CandidateError::ArithmeticOverflow)?;
        let slice = self
            .bytes
            .get(self.offset..end)
            .ok_or(CandidateError::Truncated)?;
        self.offset = end;
        slice.try_into().map_err(|_| CandidateError::Truncated)
    }

    fn slice(&mut self, length: usize) -> Result<&'a [u8], CandidateError> {
        let end = self
            .offset
            .checked_add(length)
            .ok_or(CandidateError::ArithmeticOverflow)?;
        let slice = self
            .bytes
            .get(self.offset..end)
            .ok_or(CandidateError::Truncated)?;
        self.offset = end;
        Ok(slice)
    }

    fn u8(&mut self) -> Result<u8, CandidateError> {
        Ok(self.exact::<1>()?[0])
    }

    fn u32(&mut self) -> Result<u32, CandidateError> {
        Ok(u32::from_be_bytes(self.exact()?))
    }

    fn u64(&mut self) -> Result<u64, CandidateError> {
        Ok(u64::from_be_bytes(self.exact()?))
    }
}

fn provisional_node_identity(bytes: &[u8]) -> [u8; 32] {
    let mut hasher = Sha256::new();
    hasher.update(NODE_ID_DOMAIN);
    hasher.update([0]);
    hasher.update((bytes.len() as u64).to_be_bytes());
    hasher.update(bytes);
    hasher.finalize().into()
}

fn count_actions(pczt: &Pczt) -> Result<usize, CandidateError> {
    pczt.transparent()
        .inputs()
        .len()
        .checked_add(pczt.transparent().outputs().len())
        .and_then(|count| count.checked_add(pczt.sapling().spends().len()))
        .and_then(|count| count.checked_add(pczt.sapling().outputs().len()))
        .and_then(|count| count.checked_add(pczt.orchard().actions().len()))
        .and_then(|count| count.checked_add(pczt.ironwood().actions().len()))
        .ok_or(CandidateError::ArithmeticOverflow)
}

fn checked_decoder_allocation(
    aggregate_node_bytes: usize,
    node_count: usize,
    schedule_count: usize,
) -> Result<usize, CandidateError> {
    aggregate_node_bytes
        .checked_add(
            node_count
                .checked_mul(size_of::<CandidateNode>())
                .ok_or(CandidateError::ArithmeticOverflow)?,
        )
        .and_then(|value| {
            schedule_count
                .checked_mul(size_of::<ScheduleEntry>())
                .and_then(|schedule| value.checked_add(schedule))
        })
        .ok_or(CandidateError::ArithmeticOverflow)
}

fn decode_candidate(
    bytes: &[u8],
    policy: CandidatePolicy,
) -> Result<KeylessOperationCandidate, CandidateError> {
    policy.validate()?;
    if bytes.len() > policy.max_encoded_bytes {
        return Err(CandidateError::EncodedBytes);
    }

    let mut reader = Reader::new(bytes);
    if &reader.exact::<4>()? != MAGIC || reader.u8()? != TEST_FORMAT_VERSION {
        return Err(CandidateError::UnsupportedFormat);
    }
    let network = match reader.u8()? {
        1 => NetworkId::Mainnet,
        2 => NetworkId::Testnet,
        _ => return Err(CandidateError::UnsupportedNetwork),
    };
    let correlation_id = reader.exact()?;
    let schedule_origin_height = reader.u32()?;
    let node_count = usize::try_from(reader.u32()?).map_err(|_| CandidateError::NodeCount)?;
    let schedule_count =
        usize::try_from(reader.u32()?).map_err(|_| CandidateError::ScheduleCount)?;
    if node_count == 0 || node_count > policy.max_nodes {
        return Err(CandidateError::NodeCount);
    }
    if schedule_count > policy.max_schedule_entries {
        return Err(CandidateError::ScheduleCount);
    }

    let initial_allocation = checked_decoder_allocation(0, node_count, schedule_count)?;
    if initial_allocation > policy.max_decoder_allocation_bytes {
        return Err(CandidateError::DecoderAllocation);
    }
    let mut nodes = Vec::with_capacity(node_count);
    let mut aggregate_node_bytes = 0usize;
    let mut aggregate_actions = 0usize;
    let mut identities = BTreeSet::new();
    for _ in 0..node_count {
        let length = usize::try_from(reader.u32()?).map_err(|_| CandidateError::NodeBytes)?;
        if length == 0 || length > policy.max_node_bytes {
            return Err(CandidateError::NodeBytes);
        }
        aggregate_node_bytes = aggregate_node_bytes
            .checked_add(length)
            .ok_or(CandidateError::ArithmeticOverflow)?;
        if aggregate_node_bytes > policy.max_aggregate_node_bytes {
            return Err(CandidateError::AggregateNodeBytes);
        }
        let decoder_allocation =
            checked_decoder_allocation(aggregate_node_bytes, node_count, schedule_count)?;
        if decoder_allocation > policy.max_decoder_allocation_bytes {
            return Err(CandidateError::DecoderAllocation);
        }
        let node_bytes = reader.slice(length)?;
        crate::bounded::preflight(node_bytes, policy.max_node_bytes)
            .map_err(|_| CandidateError::InvalidPczt)?;
        let pczt = Pczt::parse(node_bytes).map_err(|_| CandidateError::InvalidPczt)?;
        let actions = count_actions(&pczt)?;
        if actions > policy.max_actions_per_node {
            return Err(CandidateError::NodeActions);
        }
        aggregate_actions = aggregate_actions
            .checked_add(actions)
            .ok_or(CandidateError::ArithmeticOverflow)?;
        if aggregate_actions > policy.max_aggregate_actions {
            return Err(CandidateError::AggregateActions);
        }
        let provisional_identity = provisional_node_identity(node_bytes);
        if !identities.insert(provisional_identity) {
            return Err(CandidateError::DuplicateNode);
        }
        nodes.push(CandidateNode {
            provisional_identity,
            pczt: node_bytes.to_vec(),
            action_count: u32::try_from(actions).map_err(|_| CandidateError::ArithmeticOverflow)?,
        });
    }

    let mut schedule = Vec::with_capacity(schedule_count);
    for _ in 0..schedule_count {
        schedule.push(ScheduleEntry {
            part_index: reader.u32()?,
            child_provisional_identity: reader.exact()?,
            value_zat: reader.u64()?,
            block_offset: reader.u32()?,
        });
    }
    if reader.offset != bytes.len() {
        return Err(CandidateError::TrailingBytes);
    }
    validate_schedule(&schedule, &identities, schedule_origin_height)?;

    nodes.sort_unstable_by_key(|node| node.provisional_identity);
    let decoder_allocation =
        checked_decoder_allocation(aggregate_node_bytes, node_count, schedule_count)?;
    let resources = ResourceUsage {
        encoded_bytes: bytes.len(),
        aggregate_node_bytes,
        decoder_allocation_bytes: decoder_allocation,
        node_count,
        schedule_entry_count: schedule_count,
        aggregate_actions,
    };
    let candidate_digest = hash_candidate(
        network,
        correlation_id,
        schedule_origin_height,
        &nodes,
        &schedule,
        &resources,
    )?;
    Ok(KeylessOperationCandidate {
        network,
        correlation_id,
        schedule_origin_height,
        nodes,
        schedule,
        candidate_digest,
        resources,
    })
}

fn validate_schedule(
    schedule: &[ScheduleEntry],
    node_identities: &BTreeSet<[u8; 32]>,
    origin: u32,
) -> Result<(), CandidateError> {
    let mut parts = BTreeSet::new();
    let mut children = BTreeSet::new();
    let mut previous_offset = 0u32;
    for entry in schedule {
        if entry.value_zat == 0 || entry.value_zat > MAX_MONEY_ZAT {
            return Err(CandidateError::ScheduleValue);
        }
        if !parts.insert(entry.part_index) {
            return Err(CandidateError::SchedulePartIndex);
        }
        if !node_identities.contains(&entry.child_provisional_identity)
            || !children.insert(entry.child_provisional_identity)
        {
            return Err(CandidateError::ScheduleChildIdentity);
        }
        if entry.block_offset < previous_offset {
            return Err(CandidateError::ScheduleOrder);
        }
        origin
            .checked_add(entry.block_offset)
            .ok_or(CandidateError::ScheduleHeightOverflow)?;
        previous_offset = entry.block_offset;
    }
    if parts
        .into_iter()
        .enumerate()
        .any(|(expected, actual)| usize::try_from(actual) != Ok(expected))
    {
        return Err(CandidateError::SchedulePartIndex);
    }
    Ok(())
}

fn hash_candidate(
    network: NetworkId,
    correlation_id: [u8; 32],
    schedule_origin_height: u32,
    nodes: &[CandidateNode],
    schedule: &[ScheduleEntry],
    resources: &ResourceUsage,
) -> Result<[u8; 32], CandidateError> {
    let mut hasher = Sha256::new();
    hasher.update(CANDIDATE_DOMAIN);
    hasher.update([0]);
    hasher.update([network as u8]);
    hasher.update(correlation_id);
    hasher.update(schedule_origin_height.to_be_bytes());
    hasher.update(
        u32::try_from(nodes.len())
            .map_err(|_| CandidateError::ArithmeticOverflow)?
            .to_be_bytes(),
    );
    for node in nodes {
        hasher.update(node.provisional_identity);
        hasher.update(
            u32::try_from(node.pczt.len())
                .map_err(|_| CandidateError::ArithmeticOverflow)?
                .to_be_bytes(),
        );
        hasher.update(node.action_count.to_be_bytes());
    }
    hasher.update(
        u32::try_from(schedule.len())
            .map_err(|_| CandidateError::ArithmeticOverflow)?
            .to_be_bytes(),
    );
    for (rank, entry) in schedule.iter().enumerate() {
        hasher.update(
            u32::try_from(rank)
                .map_err(|_| CandidateError::ArithmeticOverflow)?
                .to_be_bytes(),
        );
        hasher.update(entry.part_index.to_be_bytes());
        hasher.update(entry.child_provisional_identity);
        hasher.update(entry.value_zat.to_be_bytes());
        hasher.update(entry.block_offset.to_be_bytes());
    }
    hasher.update(
        u64::try_from(resources.aggregate_node_bytes)
            .map_err(|_| CandidateError::ArithmeticOverflow)?
            .to_be_bytes(),
    );
    hasher.update(
        u64::try_from(resources.aggregate_actions)
            .map_err(|_| CandidateError::ArithmeticOverflow)?
            .to_be_bytes(),
    );
    Ok(hasher.finalize().into())
}

fn fixture_root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/producer-contract")
}

fn graph_node_bytes(graph_name: &str) -> Result<Vec<Vec<u8>>, CandidateError> {
    let graph_bytes = fs::read(fixture_root().join(graph_name))
        .map_err(|error| CandidateError::Fixture(error.to_string()))?;
    let graph: Value = serde_json::from_slice(&graph_bytes)
        .map_err(|error| CandidateError::Fixture(error.to_string()))?;
    let stages = graph["stages"]
        .as_array()
        .ok_or_else(|| CandidateError::Fixture("stages".to_owned()))?;
    let children = graph["children"]
        .as_array()
        .ok_or_else(|| CandidateError::Fixture("children".to_owned()))?;
    stages
        .iter()
        .chain(children)
        .map(|entry| {
            let fixture = entry["fixture"]
                .as_str()
                .ok_or_else(|| CandidateError::Fixture("fixture".to_owned()))?;
            fs::read(fixture_root().join(fixture).join("signer.pczt"))
                .map_err(|error| CandidateError::Fixture(error.to_string()))
        })
        .collect()
}

fn encode_candidate_for_test(
    network: NetworkId,
    correlation_id: [u8; 32],
    schedule_origin_height: u32,
    nodes: &[Vec<u8>],
    schedule: &[ScheduleEntry],
) -> Vec<u8> {
    let mut encoded = Vec::new();
    encoded.extend_from_slice(MAGIC);
    encoded.push(TEST_FORMAT_VERSION);
    encoded.push(network as u8);
    encoded.extend_from_slice(&correlation_id);
    encoded.extend_from_slice(&schedule_origin_height.to_be_bytes());
    encoded.extend_from_slice(&(nodes.len() as u32).to_be_bytes());
    encoded.extend_from_slice(&(schedule.len() as u32).to_be_bytes());
    for node in nodes {
        encoded.extend_from_slice(&(node.len() as u32).to_be_bytes());
        encoded.extend_from_slice(node);
    }
    for entry in schedule {
        encoded.extend_from_slice(&entry.part_index.to_be_bytes());
        encoded.extend_from_slice(&entry.child_provisional_identity);
        encoded.extend_from_slice(&entry.value_zat.to_be_bytes());
        encoded.extend_from_slice(&entry.block_offset.to_be_bytes());
    }
    encoded
}

fn encode_existing_candidate(
    candidate: &KeylessOperationCandidate,
    policy: CandidatePolicy,
) -> Result<Vec<u8>, CandidateError> {
    policy.validate()?;
    if candidate.nodes.is_empty() || candidate.nodes.len() > policy.max_nodes {
        return Err(CandidateError::NodeCount);
    }
    if candidate.schedule.len() > policy.max_schedule_entries {
        return Err(CandidateError::ScheduleCount);
    }
    let mut encoded_len = 4usize + 1 + 1 + 32 + 4 + 4 + 4;
    let mut aggregate_node_bytes = 0usize;
    for node in &candidate.nodes {
        if node.pczt.is_empty() || node.pczt.len() > policy.max_node_bytes {
            return Err(CandidateError::NodeBytes);
        }
        aggregate_node_bytes = aggregate_node_bytes
            .checked_add(node.pczt.len())
            .ok_or(CandidateError::ArithmeticOverflow)?;
        if aggregate_node_bytes > policy.max_aggregate_node_bytes {
            return Err(CandidateError::AggregateNodeBytes);
        }
        encoded_len = encoded_len
            .checked_add(4)
            .and_then(|length| length.checked_add(node.pczt.len()))
            .ok_or(CandidateError::ArithmeticOverflow)?;
    }
    checked_decoder_allocation(
        aggregate_node_bytes,
        candidate.nodes.len(),
        candidate.schedule.len(),
    )
    .and_then(|allocation| {
        if allocation > policy.max_decoder_allocation_bytes {
            Err(CandidateError::DecoderAllocation)
        } else {
            Ok(())
        }
    })?;
    encoded_len = encoded_len
        .checked_add(
            candidate
                .schedule
                .len()
                .checked_mul(4 + 32 + 8 + 4)
                .ok_or(CandidateError::ArithmeticOverflow)?,
        )
        .ok_or(CandidateError::ArithmeticOverflow)?;
    if encoded_len > policy.max_encoded_bytes {
        return Err(CandidateError::EncodedBytes);
    }

    let mut encoded = Vec::with_capacity(encoded_len);
    encoded.extend_from_slice(MAGIC);
    encoded.push(TEST_FORMAT_VERSION);
    encoded.push(candidate.network as u8);
    encoded.extend_from_slice(&candidate.correlation_id);
    encoded.extend_from_slice(&candidate.schedule_origin_height.to_be_bytes());
    encoded.extend_from_slice(
        &u32::try_from(candidate.nodes.len())
            .map_err(|_| CandidateError::NodeCount)?
            .to_be_bytes(),
    );
    encoded.extend_from_slice(
        &u32::try_from(candidate.schedule.len())
            .map_err(|_| CandidateError::ScheduleCount)?
            .to_be_bytes(),
    );
    for node in &candidate.nodes {
        encoded.extend_from_slice(
            &u32::try_from(node.pczt.len())
                .map_err(|_| CandidateError::NodeBytes)?
                .to_be_bytes(),
        );
        encoded.extend_from_slice(&node.pczt);
    }
    for entry in &candidate.schedule {
        encoded.extend_from_slice(&entry.part_index.to_be_bytes());
        encoded.extend_from_slice(&entry.child_provisional_identity);
        encoded.extend_from_slice(&entry.value_zat.to_be_bytes());
        encoded.extend_from_slice(&entry.block_offset.to_be_bytes());
    }
    debug_assert_eq!(encoded.len(), encoded_len);
    Ok(encoded)
}

pub(super) fn revalidate_candidate(
    candidate: &KeylessOperationCandidate,
) -> Result<(), CandidateError> {
    let policy = CandidatePolicy::fixture_evidence();
    let encoded = encode_existing_candidate(candidate, policy)?;
    let rebuilt = decode_candidate(&encoded, policy)?;
    if rebuilt != *candidate {
        return Err(CandidateError::CandidateIntegrity);
    }
    Ok(())
}

pub(super) fn refresh_fixture_candidate(
    candidate: &KeylessOperationCandidate,
) -> Result<KeylessOperationCandidate, CandidateError> {
    let policy = CandidatePolicy::fixture_evidence();
    decode_candidate(&encode_existing_candidate(candidate, policy)?, policy)
}

pub(super) fn decode_fixture_candidate(
    network: NetworkId,
    correlation_id: [u8; 32],
    schedule_origin_height: u32,
    nodes: &[Vec<u8>],
    schedule: &[FixtureScheduleEntry],
) -> Result<KeylessOperationCandidate, CandidateError> {
    let schedule = schedule
        .iter()
        .map(|entry| {
            let child = nodes
                .get(entry.local_child_pczt_index)
                .ok_or_else(|| CandidateError::Fixture("schedule child index".to_owned()))?;
            Ok(ScheduleEntry {
                part_index: entry.part_index,
                child_provisional_identity: provisional_node_identity(child),
                value_zat: entry.value_zat,
                block_offset: entry.block_offset,
            })
        })
        .collect::<Result<Vec<_>, _>>()?;
    decode_candidate(
        &encode_candidate_for_test(
            network,
            correlation_id,
            schedule_origin_height,
            nodes,
            &schedule,
        ),
        CandidatePolicy::fixture_evidence(),
    )
}

#[test]
fn actual_graph_nodes_fit_explicit_keyless_resource_bounds() {
    let cases = [
        ("preparation-direct-canonical-graph.json", 1usize),
        ("preparation-consolidation-graph.json", 3),
        ("preparation-fanout-graph.json", 15),
        ("preparation-multi-stage-graph.json", 61),
    ];
    for (graph, expected_nodes) in cases {
        let nodes = graph_node_bytes(graph).unwrap();
        let encoded = encode_candidate_for_test(NetworkId::Testnet, [7; 32], 0, &nodes, &[]);
        let candidate = decode_candidate(&encoded, CandidatePolicy::fixture_evidence()).unwrap();
        assert_eq!(candidate.resources.node_count, expected_nodes, "{graph}");
        assert_eq!(candidate.resources.schedule_entry_count, 0, "{graph}");
        assert!(candidate.resources.aggregate_node_bytes > 0, "{graph}");
        assert!(candidate.resources.aggregate_actions > 0, "{graph}");
        assert!(
            candidate.resources.decoder_allocation_bytes
                >= candidate.resources.aggregate_node_bytes
        );
    }
}

#[test]
fn node_order_is_canonical_but_schedule_execution_order_is_bound() {
    let nodes = graph_node_bytes("preparation-consolidation-graph.json").unwrap();
    let ids = nodes
        .iter()
        .map(|node| provisional_node_identity(node))
        .collect::<Vec<_>>();
    // The frozen graph proves these node bytes, but does not export its ordered
    // producer schedule. Sentinel schedule values below exercise format
    // semantics only and are not migration authority or producer evidence.
    let schedule = vec![ScheduleEntry {
        part_index: 0,
        child_provisional_identity: ids[2],
        value_zat: 100_000,
        block_offset: 4,
    }];
    let original = decode_candidate(
        &encode_candidate_for_test(NetworkId::Testnet, [9; 32], 50, &nodes, &schedule),
        CandidatePolicy::fixture_evidence(),
    )
    .unwrap();
    let mut reordered_nodes = nodes.clone();
    reordered_nodes.rotate_left(1);
    let reordered = decode_candidate(
        &encode_candidate_for_test(NetworkId::Testnet, [9; 32], 50, &reordered_nodes, &schedule),
        CandidatePolicy::fixture_evidence(),
    )
    .unwrap();
    assert_eq!(original.candidate_digest, reordered.candidate_digest);

    let fanout = graph_node_bytes("preparation-fanout-graph.json").unwrap();
    let first = provisional_node_identity(&fanout[1]);
    let second = provisional_node_identity(&fanout[2]);
    let execution = vec![
        ScheduleEntry {
            part_index: 1,
            child_provisional_identity: second,
            value_zat: 20,
            block_offset: 3,
        },
        ScheduleEntry {
            part_index: 0,
            child_provisional_identity: first,
            value_zat: 10,
            block_offset: 3,
        },
    ];
    let bound = decode_candidate(
        &encode_candidate_for_test(NetworkId::Testnet, [5; 32], 80, &fanout, &execution),
        CandidatePolicy::fixture_evidence(),
    )
    .unwrap();
    let mut permuted_execution = execution.clone();
    permuted_execution.swap(0, 1);
    let permuted = decode_candidate(
        &encode_candidate_for_test(
            NetworkId::Testnet,
            [5; 32],
            80,
            &fanout,
            &permuted_execution,
        ),
        CandidatePolicy::fixture_evidence(),
    )
    .unwrap();
    assert_ne!(bound.candidate_digest, permuted.candidate_digest);
}

#[test]
fn golden_candidate_digest_is_stable() {
    let nodes = graph_node_bytes("preparation-direct-canonical-graph.json").unwrap();
    // This is a test-format golden. The snapshot does not contain block_offset,
    // so this sentinel entry must not be promoted as an approved schedule.
    let schedule = vec![ScheduleEntry {
        part_index: 0,
        child_provisional_identity: provisional_node_identity(&nodes[0]),
        value_zat: 1,
        block_offset: 0,
    }];
    let candidate = decode_candidate(
        &encode_candidate_for_test(NetworkId::Testnet, [0x42; 32], 4_134_020, &nodes, &schedule),
        CandidatePolicy::fixture_evidence(),
    )
    .unwrap();
    assert_eq!(
        candidate.candidate_digest,
        [
            139, 241, 154, 49, 28, 40, 159, 108, 212, 19, 202, 172, 58, 233, 84, 213, 156, 24, 15,
            113, 187, 135, 205, 5, 114, 63, 52, 157, 12, 180, 179, 129,
        ]
    );
}

#[test]
fn rejects_schedule_and_resource_mutations_before_protected_validation() {
    let nodes = graph_node_bytes("preparation-consolidation-graph.json").unwrap();
    let child = provisional_node_identity(&nodes[2]);
    let valid = ScheduleEntry {
        part_index: 0,
        child_provisional_identity: child,
        value_zat: 1,
        block_offset: 0,
    };
    let decode = |schedule: &[ScheduleEntry], policy: CandidatePolicy| {
        decode_candidate(
            &encode_candidate_for_test(NetworkId::Testnet, [1; 32], 1, &nodes, schedule),
            policy,
        )
    };

    let duplicate_part = vec![
        valid.clone(),
        ScheduleEntry {
            child_provisional_identity: provisional_node_identity(&nodes[1]),
            ..valid.clone()
        },
    ];
    assert_eq!(
        decode(&duplicate_part, CandidatePolicy::fixture_evidence()),
        Err(CandidateError::SchedulePartIndex)
    );
    assert_eq!(
        decode(
            &[ScheduleEntry {
                part_index: 1,
                ..valid.clone()
            }],
            CandidatePolicy::fixture_evidence(),
        ),
        Err(CandidateError::SchedulePartIndex)
    );
    assert_eq!(
        decode(
            &[
                valid.clone(),
                ScheduleEntry {
                    part_index: 1,
                    ..valid.clone()
                },
            ],
            CandidatePolicy::fixture_evidence(),
        ),
        Err(CandidateError::ScheduleChildIdentity)
    );
    assert_eq!(
        decode(
            &[ScheduleEntry {
                child_provisional_identity: [0xff; 32],
                ..valid.clone()
            }],
            CandidatePolicy::fixture_evidence(),
        ),
        Err(CandidateError::ScheduleChildIdentity)
    );
    assert_eq!(
        decode(
            &[ScheduleEntry {
                value_zat: 0,
                ..valid.clone()
            }],
            CandidatePolicy::fixture_evidence(),
        ),
        Err(CandidateError::ScheduleValue)
    );
    assert_eq!(
        decode(
            &[ScheduleEntry {
                block_offset: u32::MAX,
                ..valid.clone()
            }],
            CandidatePolicy::fixture_evidence(),
        ),
        Err(CandidateError::ScheduleHeightOverflow)
    );
    assert_eq!(
        decode(
            &[
                ScheduleEntry {
                    part_index: 0,
                    child_provisional_identity: provisional_node_identity(&nodes[1]),
                    value_zat: 1,
                    block_offset: 2,
                },
                ScheduleEntry {
                    part_index: 1,
                    child_provisional_identity: child,
                    value_zat: 1,
                    block_offset: 1,
                },
            ],
            CandidatePolicy::fixture_evidence(),
        ),
        Err(CandidateError::ScheduleOrder)
    );

    let mut tight = CandidatePolicy::fixture_evidence();
    tight.max_node_bytes = 19_000;
    tight.max_aggregate_node_bytes = 19_000;
    assert_eq!(
        decode(&[valid], tight),
        Err(CandidateError::AggregateNodeBytes)
    );
}

#[test]
fn rejects_every_keyless_resource_class_before_large_allocation() {
    let nodes = graph_node_bytes("preparation-consolidation-graph.json").unwrap();
    let encoded = encode_candidate_for_test(NetworkId::Testnet, [2; 32], 0, &nodes, &[]);

    let mut encoded_policy = CandidatePolicy::fixture_evidence();
    encoded_policy.max_encoded_bytes = encoded.len() - 1;
    assert_eq!(
        decode_candidate(&encoded, encoded_policy),
        Err(CandidateError::EncodedBytes)
    );

    let mut count_policy = CandidatePolicy::fixture_evidence();
    count_policy.max_nodes = 2;
    assert_eq!(
        decode_candidate(&encoded, count_policy),
        Err(CandidateError::NodeCount)
    );

    let mut node_policy = CandidatePolicy::fixture_evidence();
    node_policy.max_node_bytes = nodes[0].len() - 1;
    assert_eq!(
        decode_candidate(&encoded, node_policy),
        Err(CandidateError::NodeBytes)
    );

    let mut aggregate_policy = CandidatePolicy::fixture_evidence();
    aggregate_policy.max_node_bytes = 19_000;
    aggregate_policy.max_aggregate_node_bytes = 19_000;
    assert_eq!(
        decode_candidate(&encoded, aggregate_policy),
        Err(CandidateError::AggregateNodeBytes)
    );

    let mut allocation_policy = CandidatePolicy::fixture_evidence();
    allocation_policy.max_node_bytes = 20_000;
    allocation_policy.max_aggregate_node_bytes = 30_000;
    allocation_policy.max_decoder_allocation_bytes = 30_000;
    assert_eq!(
        decode_candidate(&encoded, allocation_policy),
        Err(CandidateError::DecoderAllocation)
    );

    let mut node_actions_policy = CandidatePolicy::fixture_evidence();
    node_actions_policy.max_actions_per_node = 15;
    assert_eq!(
        decode_candidate(&encoded, node_actions_policy),
        Err(CandidateError::NodeActions)
    );

    let mut aggregate_actions_policy = CandidatePolicy::fixture_evidence();
    aggregate_actions_policy.max_actions_per_node = 16;
    aggregate_actions_policy.max_aggregate_actions = 16;
    assert_eq!(
        decode_candidate(&encoded, aggregate_actions_policy),
        Err(CandidateError::AggregateActions)
    );

    let duplicate = encode_candidate_for_test(
        NetworkId::Testnet,
        [2; 32],
        0,
        &[nodes[0].clone(), nodes[0].clone()],
        &[],
    );
    assert_eq!(
        decode_candidate(&duplicate, CandidatePolicy::fixture_evidence()),
        Err(CandidateError::DuplicateNode)
    );

    let malformed = encode_candidate_for_test(
        NetworkId::Testnet,
        [2; 32],
        0,
        &[b"PCZT\x02\0\0".to_vec()],
        &[],
    );
    assert_eq!(
        decode_candidate(&malformed, CandidatePolicy::fixture_evidence()),
        Err(CandidateError::InvalidPczt)
    );

    let child = provisional_node_identity(&nodes[2]);
    let scheduled = encode_candidate_for_test(
        NetworkId::Testnet,
        [2; 32],
        0,
        &nodes,
        &[ScheduleEntry {
            part_index: 0,
            child_provisional_identity: child,
            value_zat: 1,
            block_offset: 0,
        }],
    );
    let mut schedule_policy = CandidatePolicy::fixture_evidence();
    schedule_policy.max_schedule_entries = 0;
    assert_eq!(
        decode_candidate(&scheduled, schedule_policy),
        Err(CandidateError::ScheduleCount)
    );

    let mut trailing = encoded.clone();
    trailing.push(0);
    assert_eq!(
        decode_candidate(&trailing, CandidatePolicy::fixture_evidence()),
        Err(CandidateError::TrailingBytes)
    );
    assert_eq!(
        decode_candidate(
            &encoded[..encoded.len() - 1],
            CandidatePolicy::fixture_evidence()
        ),
        Err(CandidateError::Truncated)
    );
}

#[test]
fn actual_graph_snapshot_does_not_contain_an_ordered_schedule_projection() {
    for graph_name in [
        "preparation-direct-canonical-graph.json",
        "preparation-consolidation-graph.json",
        "preparation-fanout-graph.json",
        "preparation-multi-stage-graph.json",
    ] {
        let bytes = fs::read(fixture_root().join(graph_name)).unwrap();
        let graph: Value = serde_json::from_slice(&bytes).unwrap();
        assert!(graph.get("schedule").is_none(), "{graph_name}");
        for child in graph["children"].as_array().unwrap() {
            assert!(
                child["details"].get("block_offset").is_none(),
                "{graph_name}"
            );
        }
    }
}
