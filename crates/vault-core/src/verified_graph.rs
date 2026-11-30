//! Native checker for one ordered logical-graph round.
//!
//! The checker consumes facts emitted by the complete transaction validator.
//! Its returned prefix is computed data only: it is not admission, signing,
//! persistence, publication, or lifecycle authority.

#[cfg(test)]
use std::collections::BTreeSet;

#[cfg(test)]
thread_local! {
    static FAIL_NEXT_PRIOR_TRANSPARENT_SCRIPT_COPY: std::cell::Cell<bool> = const {
        std::cell::Cell::new(false)
    };
}

use vault_protocol::{
    AccountCommitment, NetworkId, PoolId,
    logical_manifest::{
        LogicalManifestDigest, LogicalManifestRound, LogicalOperationId, LogicalSigningManifest,
    },
};

#[cfg(test)]
use crate::transparent_inputs::TransparentOutputClassification;
use crate::{
    ReviewNetwork,
    spend_v2::{OutputRoleV2, ReviewPoolV2, ValidatedSpendV2},
    transparent_inputs::{ReviewedTransparentInput, ReviewedTransparentOutput},
};

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) struct OutputCoordinate {
    pub(crate) ordinal: u32,
    pub(crate) pool: u8,
    pub(crate) action_index: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct RetainedShieldedInput {
    pub(crate) ordinal: u32,
    pub(crate) pool: PoolId,
    pub(crate) action_index: u32,
    pub(crate) value_zat: u64,
    pub(crate) recipient: [u8; 43],
    pub(crate) nullifier: [u8; 32],
    pub(crate) note_commitment: [u8; 32],
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct RetainedShieldedOutput {
    pub(crate) ordinal: u32,
    pub(crate) pool: PoolId,
    pub(crate) action_index: u32,
    pub(crate) value_zat: u64,
    pub(crate) receiver: Option<[u8; 43]>,
    pub(crate) role: Option<OutputRoleV2>,
    pub(crate) note_commitment: [u8; 32],
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct RetainedTransparentInput {
    pub(crate) ordinal: u32,
    pub(crate) fact: ReviewedTransparentInput,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct RetainedTransparentOutput {
    pub(crate) ordinal: u32,
    pub(crate) parent_effect_hash: [u8; 32],
    pub(crate) fact: ReviewedTransparentOutput,
}

/// Native-computed facts that a later round must retain in full.
///
/// This value does not mean that a round was accepted or published.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct RetainedGraphFacts {
    pub(crate) operation_id: LogicalOperationId,
    pub(crate) manifest_digest: LogicalManifestDigest,
    pub(crate) network: NetworkId,
    pub(crate) account_commitment: AccountCommitment,
    pub(crate) next_ordinal: u32,
    pub(crate) shielded_inputs: Vec<RetainedShieldedInput>,
    pub(crate) shielded_outputs: Vec<RetainedShieldedOutput>,
    pub(crate) transparent_inputs: Vec<RetainedTransparentInput>,
    pub(crate) transparent_outputs: Vec<RetainedTransparentOutput>,
    pub(crate) consumed_outputs: Vec<OutputCoordinate>,
}

pub(crate) type GraphPrefixFacts = RetainedGraphFacts;

#[derive(Clone, Copy)]
pub(crate) struct OrderedValidatedMember<'a> {
    pub(crate) global_ordinal: u32,
    pub(crate) validated: &'a ValidatedSpendV2,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum GraphCheckError {
    ManifestRound,
    PrefixIdentity,
    MemberCount,
    MemberOrder,
    MemberIdentity,
    MemberNetwork,
    MemberAccount,
    DuplicateInput,
    AmbiguousDependency,
    BackwardDependency,
    InvalidDependencyFacts,
    DuplicateConsumption,
    MissingDeclaredEdge,
    ExtraDeclaredEdge,
    GrowthOverflow,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
struct EdgeCoordinate {
    parent_ordinal: u32,
    parent_pool: u8,
    parent_output_index: u32,
    child_ordinal: u32,
    child_pool: u8,
    child_input_index: u32,
}

#[derive(Clone, Copy)]
struct GraphGrowth {
    shielded_inputs: usize,
    shielded_outputs: usize,
    transparent_inputs: usize,
    transparent_outputs: usize,
    consumed_outputs: usize,
}

fn current_fact_count(
    members: &[OrderedValidatedMember<'_>],
    count: impl Fn(&ValidatedSpendV2) -> usize,
) -> Result<usize, GraphCheckError> {
    members
        .iter()
        .map(|member| count(member.validated))
        .try_fold(0usize, usize::checked_add)
        .ok_or(GraphCheckError::GrowthOverflow)
}

fn reserve_total<T>(items: &mut Vec<T>, total: usize) -> Result<(), GraphCheckError> {
    items
        .try_reserve_exact(total)
        .map_err(|_| GraphCheckError::GrowthOverflow)
}

fn empty_graph(
    manifest: &LogicalSigningManifest,
    growth: GraphGrowth,
) -> Result<RetainedGraphFacts, GraphCheckError> {
    let mut value = RetainedGraphFacts {
        operation_id: manifest.operation_id(),
        manifest_digest: manifest.digest(),
        network: manifest.network(),
        account_commitment: manifest.account_commitment(),
        next_ordinal: 0,
        shielded_inputs: Vec::new(),
        shielded_outputs: Vec::new(),
        transparent_inputs: Vec::new(),
        transparent_outputs: Vec::new(),
        consumed_outputs: Vec::new(),
    };
    reserve_total(&mut value.shielded_inputs, growth.shielded_inputs)?;
    reserve_total(&mut value.shielded_outputs, growth.shielded_outputs)?;
    reserve_total(&mut value.transparent_inputs, growth.transparent_inputs)?;
    reserve_total(&mut value.transparent_outputs, growth.transparent_outputs)?;
    reserve_total(&mut value.consumed_outputs, growth.consumed_outputs)?;
    Ok(value)
}

fn copy_prior_graph(
    prior: &RetainedGraphFacts,
    growth: GraphGrowth,
) -> Result<RetainedGraphFacts, GraphCheckError> {
    fn total(current: usize, additional: usize) -> Result<usize, GraphCheckError> {
        current
            .checked_add(additional)
            .ok_or(GraphCheckError::GrowthOverflow)
    }
    let mut next = RetainedGraphFacts {
        operation_id: prior.operation_id,
        manifest_digest: prior.manifest_digest,
        network: prior.network,
        account_commitment: prior.account_commitment,
        next_ordinal: prior.next_ordinal,
        shielded_inputs: Vec::new(),
        shielded_outputs: Vec::new(),
        transparent_inputs: Vec::new(),
        transparent_outputs: Vec::new(),
        consumed_outputs: Vec::new(),
    };
    reserve_total(
        &mut next.shielded_inputs,
        total(prior.shielded_inputs.len(), growth.shielded_inputs)?,
    )?;
    reserve_total(
        &mut next.shielded_outputs,
        total(prior.shielded_outputs.len(), growth.shielded_outputs)?,
    )?;
    reserve_total(
        &mut next.transparent_inputs,
        total(prior.transparent_inputs.len(), growth.transparent_inputs)?,
    )?;
    reserve_total(
        &mut next.transparent_outputs,
        total(prior.transparent_outputs.len(), growth.transparent_outputs)?,
    )?;
    reserve_total(
        &mut next.consumed_outputs,
        total(prior.consumed_outputs.len(), growth.consumed_outputs)?,
    )?;
    next.shielded_inputs
        .extend(prior.shielded_inputs.iter().cloned());
    next.shielded_outputs
        .extend(prior.shielded_outputs.iter().cloned());
    next.transparent_inputs
        .extend(prior.transparent_inputs.iter().cloned());
    for output in &prior.transparent_outputs {
        #[cfg(test)]
        if FAIL_NEXT_PRIOR_TRANSPARENT_SCRIPT_COPY.with(|fault| fault.replace(false)) {
            return Err(GraphCheckError::GrowthOverflow);
        }
        let mut script_pubkey = Vec::new();
        script_pubkey
            .try_reserve_exact(output.fact.script_pubkey.len())
            .map_err(|_| GraphCheckError::GrowthOverflow)?;
        script_pubkey.extend_from_slice(&output.fact.script_pubkey);
        next.transparent_outputs.push(RetainedTransparentOutput {
            ordinal: output.ordinal,
            parent_effect_hash: output.parent_effect_hash,
            fact: ReviewedTransparentOutput {
                action_index: output.fact.action_index,
                value_zat: output.fact.value_zat,
                script_pubkey,
                classification: output.fact.classification.clone(),
            },
        });
    }
    next.consumed_outputs
        .extend_from_slice(&prior.consumed_outputs);
    Ok(next)
}

#[cfg(test)]
pub(crate) fn fail_next_prior_transparent_script_copy_for_test() {
    FAIL_NEXT_PRIOR_TRANSPARENT_SCRIPT_COPY.with(|fault| fault.set(true));
}

pub(crate) fn check_verified_round(
    manifest: &LogicalSigningManifest,
    round: &LogicalManifestRound,
    prior: Option<&GraphPrefixFacts>,
    members: &[OrderedValidatedMember<'_>],
) -> Result<RetainedGraphFacts, GraphCheckError> {
    let canonical_round = manifest
        .rounds()
        .get(usize::try_from(round.round_index()).map_err(|_| GraphCheckError::ManifestRound)?)
        .ok_or(GraphCheckError::ManifestRound)?;
    if canonical_round != round {
        return Err(GraphCheckError::ManifestRound);
    }
    let expected_len = round
        .end_ordinal_exclusive()
        .checked_sub(round.start_ordinal())
        .and_then(|value| usize::try_from(value).ok())
        .ok_or(GraphCheckError::MemberCount)?;
    if members.len() != expected_len {
        return Err(GraphCheckError::MemberCount);
    }

    let growth = GraphGrowth {
        shielded_inputs: current_fact_count(members, |member| {
            member.verified_facts().shielded_inputs().len()
        })?,
        shielded_outputs: current_fact_count(members, |member| {
            member.verified_facts().shielded_outputs().len()
        })?,
        transparent_inputs: current_fact_count(members, |member| {
            member.verified_facts().transparent_inputs().len()
        })?,
        transparent_outputs: current_fact_count(members, |member| {
            member.verified_facts().transparent_outputs().len()
        })?,
        consumed_outputs: manifest
            .edges()
            .iter()
            .filter(|edge| {
                edge.child_ordinal() >= round.start_ordinal()
                    && edge.child_ordinal() < round.end_ordinal_exclusive()
            })
            .count(),
    };
    let mut next = match prior {
        Some(prefix)
            if prefix.operation_id == manifest.operation_id()
                && prefix.manifest_digest == manifest.digest()
                && prefix.network == manifest.network()
                && prefix.account_commitment == manifest.account_commitment()
                && prefix.next_ordinal == round.start_ordinal() =>
        {
            copy_prior_graph(prefix, growth)?
        }
        Some(_) => return Err(GraphCheckError::PrefixIdentity),
        None if round.start_ordinal() == 0 => empty_graph(manifest, growth)?,
        None => return Err(GraphCheckError::PrefixIdentity),
    };

    for (offset, member) in members.iter().enumerate() {
        let ordinal = round
            .start_ordinal()
            .checked_add(u32::try_from(offset).map_err(|_| GraphCheckError::MemberOrder)?)
            .ok_or(GraphCheckError::MemberOrder)?;
        if member.global_ordinal != ordinal {
            return Err(GraphCheckError::MemberOrder);
        }
        let child = manifest
            .children()
            .get(usize::try_from(ordinal).map_err(|_| GraphCheckError::MemberOrder)?)
            .ok_or(GraphCheckError::MemberOrder)?;
        if child.ordinal() != ordinal
            || child.request_id() != *member.validated.request_id()
            || child.request_digest() != *member.validated.request_digest()
        {
            return Err(GraphCheckError::MemberIdentity);
        }
        if review_network(member.validated.review().network) != Some(manifest.network()) {
            return Err(GraphCheckError::MemberNetwork);
        }
        if member.validated.account_commitment() != manifest.account_commitment() {
            return Err(GraphCheckError::MemberAccount);
        }
        append_member(&mut next, ordinal, member.validated)?;
    }

    validate_unique_inputs(&next)?;
    let actual = actual_edges_for_round(&next, round)?;
    let declared_count = manifest
        .edges()
        .iter()
        .filter(|edge| {
            edge.child_ordinal() >= round.start_ordinal()
                && edge.child_ordinal() < round.end_ordinal_exclusive()
        })
        .count();
    let mut declared = Vec::new();
    declared
        .try_reserve_exact(declared_count)
        .map_err(|_| GraphCheckError::GrowthOverflow)?;
    declared.extend(
        manifest
            .edges()
            .iter()
            .filter(|edge| {
                edge.child_ordinal() >= round.start_ordinal()
                    && edge.child_ordinal() < round.end_ordinal_exclusive()
            })
            .map(|edge| EdgeCoordinate {
                parent_ordinal: edge.parent_ordinal(),
                parent_pool: edge.parent_pool() as u8,
                parent_output_index: edge.parent_output_index(),
                child_ordinal: edge.child_ordinal(),
                child_pool: edge.child_pool() as u8,
                child_input_index: edge.child_input_index(),
            }),
    );
    let mut actual = actual;
    actual.sort_unstable();
    declared.sort_unstable();
    if actual != declared {
        if actual.iter().any(|edge| !declared.contains(edge)) {
            return Err(GraphCheckError::MissingDeclaredEdge);
        }
        return Err(GraphCheckError::ExtraDeclaredEdge);
    }
    for edge in actual {
        let coordinate = OutputCoordinate {
            ordinal: edge.parent_ordinal,
            pool: edge.parent_pool,
            action_index: edge.parent_output_index,
        };
        if next.consumed_outputs.contains(&coordinate) {
            return Err(GraphCheckError::DuplicateConsumption);
        }
        next.consumed_outputs.push(coordinate);
    }
    next.next_ordinal = round.end_ordinal_exclusive();
    Ok(next)
}

fn review_network(network: ReviewNetwork) -> Option<NetworkId> {
    match network {
        ReviewNetwork::Mainnet => Some(NetworkId::Mainnet),
        ReviewNetwork::Testnet => Some(NetworkId::Testnet),
    }
}

fn pool_id(pool: ReviewPoolV2) -> PoolId {
    match pool {
        ReviewPoolV2::Transparent => PoolId::Transparent,
        ReviewPoolV2::Orchard => PoolId::Orchard,
        ReviewPoolV2::Ironwood => PoolId::Ironwood,
        ReviewPoolV2::Sapling => PoolId::Sapling,
    }
}

fn append_member(
    next: &mut RetainedGraphFacts,
    ordinal: u32,
    validated: &ValidatedSpendV2,
) -> Result<(), GraphCheckError> {
    let facts = validated.verified_facts();
    for input in facts.shielded_inputs() {
        next.shielded_inputs.push(RetainedShieldedInput {
            ordinal,
            pool: pool_id(input.pool()),
            action_index: input.action_index(),
            value_zat: input.value_zat(),
            recipient: *input.recipient(),
            nullifier: *input.nullifier(),
            note_commitment: *input.note_commitment(),
        });
    }
    for output in facts.shielded_outputs() {
        next.shielded_outputs.push(RetainedShieldedOutput {
            ordinal,
            pool: pool_id(output.pool()),
            action_index: output.action_index(),
            value_zat: output.value_zat(),
            receiver: output.receiver().copied(),
            role: output.role(),
            note_commitment: *output.note_commitment(),
        });
    }
    next.transparent_inputs.extend(
        facts
            .transparent_inputs()
            .iter()
            .cloned()
            .map(|fact| RetainedTransparentInput { ordinal, fact }),
    );
    for output in facts.transparent_outputs() {
        let mut script_pubkey = Vec::new();
        script_pubkey
            .try_reserve_exact(output.script_pubkey.len())
            .map_err(|_| GraphCheckError::GrowthOverflow)?;
        script_pubkey.extend_from_slice(&output.script_pubkey);
        next.transparent_outputs.push(RetainedTransparentOutput {
            ordinal,
            parent_effect_hash: *facts.effect_hash(),
            fact: ReviewedTransparentOutput {
                action_index: output.action_index,
                value_zat: output.value_zat,
                script_pubkey,
                classification: output.classification.clone(),
            },
        });
    }
    Ok(())
}

fn validate_unique_inputs(facts: &RetainedGraphFacts) -> Result<(), GraphCheckError> {
    let mut nullifiers = Vec::new();
    nullifiers
        .try_reserve_exact(facts.shielded_inputs.len())
        .map_err(|_| GraphCheckError::GrowthOverflow)?;
    for input in &facts.shielded_inputs {
        let key = (input.pool as u8, input.nullifier);
        if nullifiers.contains(&key) {
            return Err(GraphCheckError::DuplicateInput);
        }
        nullifiers.push(key);
    }
    let mut outpoints = Vec::new();
    outpoints
        .try_reserve_exact(facts.transparent_inputs.len())
        .map_err(|_| GraphCheckError::GrowthOverflow)?;
    for input in &facts.transparent_inputs {
        let key = (input.fact.prevout_txid, input.fact.prevout_index);
        if outpoints.contains(&key) {
            return Err(GraphCheckError::DuplicateInput);
        }
        outpoints.push(key);
    }
    Ok(())
}

fn actual_edges_for_round(
    facts: &RetainedGraphFacts,
    round: &LogicalManifestRound,
) -> Result<Vec<EdgeCoordinate>, GraphCheckError> {
    let current_inputs = facts
        .shielded_inputs
        .iter()
        .filter(|input| {
            input.ordinal >= round.start_ordinal() && input.ordinal < round.end_ordinal_exclusive()
        })
        .count()
        .checked_add(
            facts
                .transparent_inputs
                .iter()
                .filter(|input| {
                    input.ordinal >= round.start_ordinal()
                        && input.ordinal < round.end_ordinal_exclusive()
                })
                .count(),
        )
        .ok_or(GraphCheckError::GrowthOverflow)?;
    let mut edges = Vec::new();
    edges
        .try_reserve_exact(current_inputs)
        .map_err(|_| GraphCheckError::GrowthOverflow)?;
    for input in facts.shielded_inputs.iter().filter(|input| {
        input.ordinal >= round.start_ordinal() && input.ordinal < round.end_ordinal_exclusive()
    }) {
        let mut candidate = None;
        for output in facts.shielded_outputs.iter().filter(|output| {
            output.pool == input.pool && output.note_commitment == input.note_commitment
        }) {
            if output.ordinal >= input.ordinal {
                return Err(GraphCheckError::BackwardDependency);
            }
            if candidate.is_some() {
                return Err(GraphCheckError::AmbiguousDependency);
            }
            candidate = Some(output);
        }
        if let Some(output) = candidate {
            if output.value_zat == 0
                || output.value_zat != input.value_zat
                || output.receiver != Some(input.recipient)
                || !matches!(
                    output.role,
                    Some(OutputRoleV2::OwnedExternalPayment | OutputRoleV2::OwnedInternal)
                )
            {
                return Err(GraphCheckError::InvalidDependencyFacts);
            }
            let edge = EdgeCoordinate {
                parent_ordinal: output.ordinal,
                parent_pool: output.pool as u8,
                parent_output_index: output.action_index,
                child_ordinal: input.ordinal,
                child_pool: input.pool as u8,
                child_input_index: input.action_index,
            };
            if facts.consumed_outputs.contains(&OutputCoordinate {
                ordinal: output.ordinal,
                pool: output.pool as u8,
                action_index: output.action_index,
            }) {
                return Err(GraphCheckError::DuplicateConsumption);
            }
            if edges.contains(&edge) {
                return Err(GraphCheckError::AmbiguousDependency);
            }
            edges.push(edge);
        }
    }

    for input in facts.transparent_inputs.iter().filter(|input| {
        input.ordinal >= round.start_ordinal() && input.ordinal < round.end_ordinal_exclusive()
    }) {
        let mut candidate = None;
        for output in facts.transparent_outputs.iter().filter(|output| {
            output.parent_effect_hash == input.fact.prevout_txid
                && output.fact.action_index == input.fact.prevout_index
        }) {
            if output.ordinal >= input.ordinal {
                return Err(GraphCheckError::BackwardDependency);
            }
            if candidate.is_some() {
                return Err(GraphCheckError::AmbiguousDependency);
            }
            candidate = Some(output);
        }
        if let Some(output) = candidate {
            if output.fact.value_zat == 0
                || output.fact.value_zat != input.fact.value_zat
                || !transparent_script_matches(&input.fact, &output.fact)
            {
                return Err(GraphCheckError::InvalidDependencyFacts);
            }
            let coordinate = OutputCoordinate {
                ordinal: output.ordinal,
                pool: PoolId::Transparent as u8,
                action_index: output.fact.action_index,
            };
            if facts.consumed_outputs.contains(&coordinate) {
                return Err(GraphCheckError::DuplicateConsumption);
            }
            let edge = EdgeCoordinate {
                parent_ordinal: output.ordinal,
                parent_pool: PoolId::Transparent as u8,
                parent_output_index: output.fact.action_index,
                child_ordinal: input.ordinal,
                child_pool: PoolId::Transparent as u8,
                child_input_index: input.fact.action_index,
            };
            if edges.contains(&edge) {
                return Err(GraphCheckError::AmbiguousDependency);
            }
            edges.push(edge);
        }
    }

    // A later output matching any earlier required input is a backwards
    // relation even when the host omitted it from the manifest.
    for output in facts.shielded_outputs.iter().filter(|output| {
        output.ordinal >= round.start_ordinal() && output.ordinal < round.end_ordinal_exclusive()
    }) {
        if facts.shielded_inputs.iter().any(|input| {
            input.ordinal < output.ordinal
                && input.pool == output.pool
                && input.note_commitment == output.note_commitment
        }) {
            return Err(GraphCheckError::BackwardDependency);
        }
    }
    for output in facts.transparent_outputs.iter().filter(|output| {
        output.ordinal >= round.start_ordinal() && output.ordinal < round.end_ordinal_exclusive()
    }) {
        if facts.transparent_inputs.iter().any(|input| {
            input.ordinal < output.ordinal
                && input.fact.prevout_txid == output.parent_effect_hash
                && input.fact.prevout_index == output.fact.action_index
        }) {
            return Err(GraphCheckError::BackwardDependency);
        }
    }
    edges.sort_unstable();
    Ok(edges)
}

fn transparent_script_matches(
    input: &ReviewedTransparentInput,
    output: &ReviewedTransparentOutput,
) -> bool {
    use zcash_script::script::Evaluable;

    secp256k1::PublicKey::from_slice(&input.pubkey)
        .ok()
        .map(|pubkey| {
            transparent::address::TransparentAddress::from_pubkey(&pubkey)
                .script()
                .to_bytes()
                == output.script_pubkey
        })
        .unwrap_or(false)
}

pub(crate) mod prefix;

#[cfg(test)]
pub(crate) mod tests {
    use std::{
        fs,
        path::{Path, PathBuf},
    };

    use serde_json::Value;
    use sha2::{Digest as _, Sha256};
    use vault_protocol::{
        AccountCommitment, AccountExport, Message, SeedFingerprint, SigningRequest, UrMessageType,
        logical_manifest::{LogicalManifestChild, LogicalManifestEdge, LogicalSigningManifest},
        signing_round::{SigningRoundRequest, SigningRoundRequestChild},
    };
    use zcash_address::unified::{Encoding, Fvk, Ufvk};
    use zcash_keys::keys::UnifiedSpendingKey;
    use zcash_protocol::consensus::{Network, Parameters};
    use zip32::AccountId;

    use crate::{
        AccountContext,
        signing_account::SigningAccountContext,
        spend_v2::{SpendPolicyV2, SpendScopeV2, validate_spend_v2},
    };

    use super::*;

    pub(crate) struct LoadedFixture {
        pub(crate) name: String,
        pub(crate) validated: Vec<ValidatedSpendV2>,
        pub(crate) manifest: LogicalSigningManifest,
        pub(crate) expected_edges: usize,
        pub(crate) account: AccountContext,
        pub(crate) requests: Vec<vault_protocol::SigningRequest>,
    }

    pub(super) struct ValidatedRoundFixture {
        account_commitment: AccountCommitment,
        members: Vec<ValidatedSpendV2>,
    }

    impl ValidatedRoundFixture {
        pub(super) fn account_commitment(&self) -> AccountCommitment {
            self.account_commitment
        }
        pub(super) fn members(&self) -> &[ValidatedSpendV2] {
            &self.members
        }
    }

    fn fixture_root() -> PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/approved-schedule-producer")
    }

    const PUBLIC_BIP39_VAULT_SEED: [u8; 64] = [
        0x40, 0x8b, 0x28, 0x5c, 0x12, 0x38, 0x36, 0x00, 0x4f, 0x4b, 0x88, 0x42, 0xc8, 0x93, 0x24,
        0xc1, 0xf0, 0x13, 0x82, 0x45, 0x0c, 0x0d, 0x43, 0x9a, 0xf3, 0x45, 0xba, 0x7f, 0xc4, 0x9a,
        0xcf, 0x70, 0x54, 0x89, 0xc6, 0xfc, 0x77, 0xdb, 0xd4, 0xe3, 0xdc, 0x1d, 0xd8, 0xcc, 0x6b,
        0xc9, 0xf0, 0x43, 0xdb, 0x8a, 0xda, 0x1e, 0x24, 0x3c, 0x4a, 0x0e, 0xaf, 0xb2, 0x90, 0xd3,
        0x99, 0x48, 0x08, 0x40,
    ];

    fn current_account_export(network: NetworkId, seed: &[u8]) -> AccountExport {
        let params = match network {
            NetworkId::Mainnet => Network::MainNetwork,
            NetworkId::Testnet => Network::TestNetwork,
        };
        let full = UnifiedSpendingKey::from_seed(&params, seed, AccountId::ZERO)
            .unwrap()
            .to_unified_full_viewing_key();
        let transparent: [u8; 65] = full.transparent().unwrap().serialize().try_into().unwrap();
        let ufvk = Ufvk::try_from_items(vec![
            Fvk::Orchard(full.orchard().unwrap().to_bytes()),
            Fvk::Sapling(full.sapling().unwrap().to_bytes()),
            Fvk::P2pkh(transparent),
        ])
        .unwrap()
        .encode(&params.network_type());
        AccountExport::new(
            network,
            0,
            SeedFingerprint::new(
                zip32::fingerprint::SeedFingerprint::from_seed(seed)
                    .unwrap()
                    .to_bytes(),
            ),
            ufvk,
        )
        .unwrap()
    }

    fn project_round_zero(
        frozen: &SigningRoundRequest,
        account: &AccountExport,
    ) -> SigningRoundRequest {
        let frozen_manifest = frozen.manifest().unwrap();
        let children = frozen
            .children()
            .iter()
            .map(|child| {
                SigningRoundRequestChild::new(
                    child.global_ordinal(),
                    SigningRequest::new(
                        child.request().request_id,
                        child.request().network,
                        account.account_commitment,
                        child.request().pczt().to_vec(),
                    )
                    .unwrap(),
                )
            })
            .collect::<Vec<_>>();
        let manifest = LogicalSigningManifest::new(
            frozen_manifest.operation_id(),
            frozen_manifest.network(),
            account.account_commitment,
            children
                .iter()
                .map(|child| {
                    LogicalManifestChild::new(
                        child.global_ordinal(),
                        child.request().request_id,
                        child.request().request_digest,
                    )
                })
                .collect(),
            frozen_manifest.rounds().to_vec(),
            frozen_manifest.edges().to_vec(),
        )
        .unwrap();
        SigningRoundRequest::round_zero(manifest, children).unwrap()
    }

    fn hex_sha256(bytes: &[u8]) -> String {
        Sha256::digest(bytes)
            .iter()
            .map(|byte| format!("{byte:02x}"))
            .collect()
    }

    fn read_verified(root: &Path, entry: &Value) -> Vec<u8> {
        let path = entry["path"].as_str().expect("fixture path");
        let bytes = fs::read(root.join(path)).expect("fixture file");
        assert_eq!(entry["bytes"].as_u64(), Some(bytes.len() as u64));
        assert_eq!(entry["sha256"].as_str(), Some(hex_sha256(&bytes).as_str()));
        bytes
    }

    fn pool_key(pool: PoolId) -> u8 {
        pool as u8
    }

    pub(super) fn derive_edges(validated: &[&ValidatedSpendV2]) -> Vec<LogicalManifestEdge> {
        let mut edges = Vec::new();
        for (child_ordinal, child) in validated.iter().enumerate() {
            for input in child.verified_facts().shielded_inputs() {
                let input_pool = pool_id(input.pool());
                for (parent_ordinal, parent) in validated[..child_ordinal].iter().enumerate() {
                    for output in parent.verified_facts().shielded_outputs() {
                        if pool_id(output.pool()) == input_pool
                            && output.note_commitment() == input.note_commitment()
                        {
                            edges.push(LogicalManifestEdge::new(
                                parent_ordinal as u32,
                                input_pool,
                                output.action_index(),
                                child_ordinal as u32,
                                input_pool,
                                input.action_index(),
                            ));
                        }
                    }
                }
            }
            for input in child.verified_facts().transparent_inputs() {
                for (parent_ordinal, parent) in validated[..child_ordinal].iter().enumerate() {
                    for output in parent.verified_facts().transparent_outputs() {
                        if parent.verified_facts().effect_hash() == &input.prevout_txid
                            && output.action_index == input.prevout_index
                        {
                            edges.push(LogicalManifestEdge::new(
                                parent_ordinal as u32,
                                PoolId::Transparent,
                                output.action_index,
                                child_ordinal as u32,
                                PoolId::Transparent,
                                input.action_index,
                            ));
                        }
                    }
                }
            }
        }
        edges.sort_by_key(|edge| {
            (
                edge.parent_ordinal(),
                pool_key(edge.parent_pool()),
                edge.parent_output_index(),
                edge.child_ordinal(),
                pool_key(edge.child_pool()),
                edge.child_input_index(),
            )
        });
        edges
    }

    pub(crate) fn load_fixture(
        name: &str,
        expected_nodes: usize,
        expected_edges: usize,
    ) -> LoadedFixture {
        let approved_root = fixture_root();
        let index_bytes = fs::read(approved_root.join("INDEX.json")).unwrap();
        crate::public_fixture_publication::assert_published(
            "fixtures/approved-schedule-producer/INDEX.json",
            &index_bytes,
        );
        let index: Value = serde_json::from_slice(&index_bytes).unwrap();
        assert_eq!(
            index["schema"].as_str(),
            Some("vizor.producer-approved-schedule.index.v1")
        );
        let index_entry = index["fixtures"]
            .as_array()
            .unwrap()
            .iter()
            .find(|entry| entry["fixture"].as_str() == Some(name))
            .unwrap();
        let root = approved_root.join(name);
        let manifest_bytes = read_verified(&root, &index_entry["manifest"]);
        let fixture: Value = serde_json::from_slice(&manifest_bytes).unwrap();
        assert_eq!(
            fixture["schema"].as_str(),
            Some("vizor.producer-approved-schedule.fixture.v1")
        );
        assert_eq!(fixture["network"].as_str(), Some("testnet"));
        assert_eq!(fixture["node_count"].as_u64(), Some(expected_nodes as u64));
        assert_eq!(fixture["source"], index["source"]);

        let account_bytes = read_verified(&root, &fixture["account_export"]);
        let Message::AccountExport(export) =
            Message::decode_for_ur_type(UrMessageType::Account.as_str(), &account_bytes).unwrap()
        else {
            panic!("account export");
        };
        assert!(AccountContext::from_account_export(&export).is_err());
        let account = AccountContext::from_synthetic_seed(NetworkId::Testnet, &[0; 32]).unwrap();
        assert_eq!(account.network(), NetworkId::Testnet);
        assert_ne!(account.account_commitment(), export.account_commitment);

        let nodes = fixture["nodes"].as_array().unwrap();
        assert_eq!(nodes.len(), expected_nodes);
        let mut validated = Vec::with_capacity(nodes.len());
        let mut requests = Vec::with_capacity(nodes.len());
        for (index, node) in nodes.iter().enumerate() {
            assert_eq!(node["local_pczt_index"].as_u64(), Some(index as u64));
            let request_bytes = read_verified(&root, &node["single_request"]);
            let compact = read_verified(&root, &node["compact"]);
            let _original = read_verified(&root, &node["original"]);
            let _resolved = read_verified(&root, &node["resolved"]);
            let Message::SigningRequest(frozen_request) =
                Message::decode_for_ur_type(UrMessageType::SignRequest.as_str(), &request_bytes)
                    .unwrap()
            else {
                panic!("signing request");
            };
            assert_eq!(frozen_request.pczt(), compact);
            assert_eq!(frozen_request.account_commitment, export.account_commitment);
            let request = vault_protocol::SigningRequest::new(
                frozen_request.request_id,
                frozen_request.network,
                account.account_commitment(),
                frozen_request.pczt().to_vec(),
            )
            .unwrap();
            validated.push(
                validate_spend_v2(
                    SpendPolicyV2::provisional(NetworkId::Testnet),
                    &request,
                    &account,
                    SpendScopeV2::Single,
                )
                .unwrap(),
            );
            requests.push(request);
        }

        let children = validated
            .iter()
            .enumerate()
            .map(|(ordinal, item)| {
                LogicalManifestChild::new(
                    ordinal as u32,
                    *item.request_id(),
                    *item.request_digest(),
                )
            })
            .collect();
        let rounds = (0..expected_nodes)
            .map(|ordinal| {
                LogicalManifestRound::new(ordinal as u32, ordinal as u32, ordinal as u32 + 1)
            })
            .collect();
        let edges = derive_edges(&validated.iter().collect::<Vec<_>>());
        assert_eq!(edges.len(), expected_edges);
        let manifest = LogicalSigningManifest::new(
            LogicalOperationId::new(Sha256::digest(&manifest_bytes).into()),
            NetworkId::Testnet,
            account.account_commitment(),
            children,
            rounds,
            edges,
        )
        .unwrap();
        LoadedFixture {
            name: name.to_owned(),
            validated,
            manifest,
            expected_edges,
            account,
            requests,
        }
    }

    #[test]
    fn approved_fixtures_preserve_exact_graphs_across_one_child_rounds() {
        let mut observed_shielded_pools = BTreeSet::new();
        for (name, nodes, edges) in [
            ("direct-canonical", 1, 0),
            ("consolidation", 3, 2),
            ("fanout", 15, 14),
            ("multi-stage", 61, 60),
        ] {
            let fixture = load_fixture(name, nodes, edges);
            observed_shielded_pools.extend(fixture.validated.iter().flat_map(|validated| {
                validated
                    .verified_facts()
                    .shielded_inputs()
                    .iter()
                    .map(|input| pool_id(input.pool()) as u8)
            }));
            let mut prefix = None;
            let mut maximum_capacities = [0usize; 4];
            for ordinal in 0..fixture.validated.len() {
                let member = OrderedValidatedMember {
                    global_ordinal: ordinal as u32,
                    validated: &fixture.validated[ordinal],
                };
                prefix = Some(
                    check_verified_round(
                        &fixture.manifest,
                        &fixture.manifest.rounds()[ordinal],
                        prefix.as_ref(),
                        &[member],
                    )
                    .unwrap_or_else(|error| panic!("{} round {ordinal}: {error:?}", fixture.name)),
                );
                let current = prefix.as_ref().unwrap();
                maximum_capacities[0] =
                    maximum_capacities[0].max(current.shielded_inputs.capacity());
                maximum_capacities[1] =
                    maximum_capacities[1].max(current.shielded_outputs.capacity());
                maximum_capacities[2] =
                    maximum_capacities[2].max(current.transparent_inputs.capacity());
                maximum_capacities[3] =
                    maximum_capacities[3].max(current.transparent_outputs.capacity());
            }
            let prefix = prefix.unwrap();
            assert_eq!(prefix.next_ordinal, nodes as u32);
            assert_eq!(prefix.consumed_outputs.len(), fixture.expected_edges);
            if nodes > 1 {
                assert!(fixture.manifest.edges().iter().any(|edge| {
                    edge.parent_ordinal() < edge.child_ordinal()
                        && fixture.manifest.rounds()[edge.parent_ordinal() as usize].round_index()
                            != fixture.manifest.rounds()[edge.child_ordinal() as usize]
                                .round_index()
                }));
            }
            let transparent_script_capacity = prefix
                .transparent_outputs
                .iter()
                .map(|output| output.fact.script_pubkey.capacity())
                .sum::<usize>();
            println!(
                "{}",
                serde_json::json!({
                    "schema": "vault.test-only-retained-graph-footprint.v1",
                    "fixture": fixture.name,
                    "nodes": nodes,
                    "edges": edges,
                    "final": {
                        "shielded_inputs": {"len": prefix.shielded_inputs.len(), "capacity": prefix.shielded_inputs.capacity()},
                        "shielded_outputs": {"len": prefix.shielded_outputs.len(), "capacity": prefix.shielded_outputs.capacity()},
                        "transparent_inputs": {"len": prefix.transparent_inputs.len(), "capacity": prefix.transparent_inputs.capacity()},
                        "transparent_outputs": {"len": prefix.transparent_outputs.len(), "capacity": prefix.transparent_outputs.capacity()},
                        "transparent_script_capacity_bytes": transparent_script_capacity,
                        "consumed_outputs": prefix.consumed_outputs.len(),
                    },
                    "maximum_vec_capacity_along_single_child_rounds": {
                        "shielded_inputs": maximum_capacities[0],
                        "shielded_outputs": maximum_capacities[1],
                        "transparent_inputs": maximum_capacities[2],
                        "transparent_outputs": maximum_capacities[3],
                    },
                    "size_of_bytes": {
                        "prefix_owner": std::mem::size_of::<RetainedGraphFacts>(),
                        "shielded_input_record": std::mem::size_of::<RetainedShieldedInput>(),
                        "shielded_output_record": std::mem::size_of::<RetainedShieldedOutput>(),
                        "transparent_input_record": std::mem::size_of::<RetainedTransparentInput>(),
                        "transparent_output_record": std::mem::size_of::<RetainedTransparentOutput>(),
                        "consumed_coordinate_record": std::mem::size_of::<OutputCoordinate>(),
                    },
                    "not_measured": [
                        "temporary_edge_sorting_vec_capacity",
                        "transient_lookup_allocations",
                        "transient_clone_allocations",
                        "crypto_allocations",
                        "peak_process_memory",
                        "canonical_prefix_serialization"
                    ],
                    "canonical_prefix_serialization": "NOT_IMPLEMENTED",
                    "authority": "computed test-only facts; not acceptance or publication authority"
                })
            );
        }
        assert!(observed_shielded_pools.contains(&(PoolId::Orchard as u8)));
        // The retained producer corpus uses Orchard dependencies; explicit
        // Ironwood and transparent relation tests below cover the other
        // admitted pools without inventing corpus contents.
    }

    fn empty_prefix() -> RetainedGraphFacts {
        RetainedGraphFacts {
            operation_id: LogicalOperationId::new([7; 32]),
            manifest_digest: LogicalManifestDigest::new([8; 32]),
            network: NetworkId::Testnet,
            account_commitment: AccountCommitment::new([9; 32]),
            next_ordinal: 0,
            shielded_inputs: vec![],
            shielded_outputs: vec![],
            transparent_inputs: vec![],
            transparent_outputs: vec![],
            consumed_outputs: Vec::new(),
        }
    }

    fn shielded_input(ordinal: u32, pool: PoolId, action: u32, cmx: u8) -> RetainedShieldedInput {
        RetainedShieldedInput {
            ordinal,
            pool,
            action_index: action,
            value_zat: 10,
            recipient: [cmx; 43],
            nullifier: [action as u8 + 1; 32],
            note_commitment: [cmx; 32],
        }
    }

    fn shielded_output(ordinal: u32, pool: PoolId, action: u32, cmx: u8) -> RetainedShieldedOutput {
        RetainedShieldedOutput {
            ordinal,
            pool,
            action_index: action,
            value_zat: 10,
            receiver: Some([cmx; 43]),
            role: Some(OutputRoleV2::OwnedInternal),
            note_commitment: [cmx; 32],
        }
    }

    #[test]
    fn prior_edge_is_not_rediscovered_but_a_second_consumer_is_rejected() {
        let mut facts = empty_prefix();
        facts.next_ordinal = 2;
        facts
            .shielded_outputs
            .push(shielded_output(0, PoolId::Orchard, 0, 1));
        facts
            .shielded_inputs
            .push(shielded_input(1, PoolId::Orchard, 0, 1));
        facts.consumed_outputs.push(OutputCoordinate {
            ordinal: 0,
            pool: PoolId::Orchard as u8,
            action_index: 0,
        });
        let round = LogicalManifestRound::new(2, 2, 3);
        assert_eq!(actual_edges_for_round(&facts, &round).unwrap().len(), 0);

        facts
            .shielded_inputs
            .push(shielded_input(2, PoolId::Orchard, 1, 1));
        assert_eq!(
            actual_edges_for_round(&facts, &round),
            Err(GraphCheckError::DuplicateConsumption)
        );
    }

    #[test]
    fn child_traversal_does_not_depend_on_manifest_parent_sort_order() {
        let mut facts = empty_prefix();
        facts.shielded_outputs.extend([
            shielded_output(0, PoolId::Orchard, 5, 1),
            shielded_output(1, PoolId::Ironwood, 1, 2),
        ]);
        facts.shielded_inputs.extend([
            shielded_input(2, PoolId::Ironwood, 9, 2),
            shielded_input(2, PoolId::Orchard, 3, 1),
        ]);
        let edges = actual_edges_for_round(&facts, &LogicalManifestRound::new(1, 2, 3)).unwrap();
        assert_eq!(edges.len(), 2);
        assert_eq!(edges.first().unwrap().parent_ordinal, 0);
    }

    #[test]
    fn zero_padding_ambiguity_and_backwards_relations_fail_closed() {
        let round = LogicalManifestRound::new(1, 1, 2);
        let mut zero = empty_prefix();
        zero.shielded_outputs
            .push(shielded_output(0, PoolId::Orchard, 0, 1));
        zero.shielded_outputs[0].value_zat = 0;
        zero.shielded_outputs[0].receiver = None;
        zero.shielded_outputs[0].role = None;
        zero.shielded_inputs
            .push(shielded_input(1, PoolId::Orchard, 0, 1));
        assert_eq!(
            actual_edges_for_round(&zero, &round),
            Err(GraphCheckError::InvalidDependencyFacts)
        );

        let mut ambiguous = zero.clone();
        ambiguous.shielded_outputs.clear();
        ambiguous.shielded_outputs.extend([
            shielded_output(0, PoolId::Orchard, 0, 1),
            shielded_output(0, PoolId::Orchard, 1, 1),
        ]);
        assert_eq!(
            actual_edges_for_round(&ambiguous, &round),
            Err(GraphCheckError::AmbiguousDependency)
        );

        let mut backwards = empty_prefix();
        backwards
            .shielded_inputs
            .push(shielded_input(0, PoolId::Orchard, 0, 1));
        backwards
            .shielded_outputs
            .push(shielded_output(1, PoolId::Orchard, 0, 1));
        assert_eq!(
            actual_edges_for_round(&backwards, &round),
            Err(GraphCheckError::BackwardDependency)
        );
    }

    #[test]
    fn duplicate_nullifier_is_rejected_across_rounds() {
        let mut facts = empty_prefix();
        facts.shielded_inputs.extend([
            shielded_input(0, PoolId::Ironwood, 0, 1),
            shielded_input(1, PoolId::Ironwood, 0, 2),
        ]);
        facts.shielded_inputs[1].nullifier = facts.shielded_inputs[0].nullifier;
        assert_eq!(
            validate_unique_inputs(&facts),
            Err(GraphCheckError::DuplicateInput)
        );
    }

    #[test]
    fn transparent_dependency_matches_value_owner_script_and_outpoint() {
        use zcash_script::script::Evaluable;

        let pubkey = secp256k1::PublicKey::from_secret_key(
            &secp256k1::SecretKey::from_secret_bytes([3; 32]).unwrap(),
        )
        .serialize();
        let script = transparent::address::TransparentAddress::from_pubkey(
            &secp256k1::PublicKey::from_slice(&pubkey).unwrap(),
        )
        .script()
        .to_bytes();
        let mut facts = empty_prefix();
        facts.transparent_outputs.push(RetainedTransparentOutput {
            ordinal: 0,
            parent_effect_hash: [4; 32],
            fact: ReviewedTransparentOutput {
                action_index: 2,
                value_zat: 50,
                script_pubkey: script,
                classification: TransparentOutputClassification::VerifiedChange {
                    pubkey,
                    scope: crate::transparent_inputs::TransparentInputScope::Ephemeral,
                    child_index: 7,
                },
            },
        });
        facts.transparent_inputs.push(RetainedTransparentInput {
            ordinal: 1,
            fact: ReviewedTransparentInput {
                action_index: 5,
                prevout_txid: [4; 32],
                prevout_index: 2,
                value_zat: 50,
                pubkey,
                scope: crate::transparent_inputs::TransparentInputScope::Ephemeral,
                child_index: 7,
                sighash_type: 1,
                sighash: [6; 32],
            },
        });
        let edges = actual_edges_for_round(&facts, &LogicalManifestRound::new(1, 1, 2)).unwrap();
        assert_eq!(
            edges,
            vec![EdgeCoordinate {
                parent_ordinal: 0,
                parent_pool: PoolId::Transparent as u8,
                parent_output_index: 2,
                child_ordinal: 1,
                child_pool: PoolId::Transparent as u8,
                child_input_index: 5,
            }]
        );
        facts.transparent_outputs[0].fact.value_zat = 0;
        assert_eq!(
            actual_edges_for_round(&facts, &LogicalManifestRound::new(1, 1, 2)),
            Err(GraphCheckError::InvalidDependencyFacts)
        );
    }

    fn manifest_with_edges(
        fixture: &LoadedFixture,
        edges: Vec<LogicalManifestEdge>,
    ) -> LogicalSigningManifest {
        LogicalSigningManifest::new(
            fixture.manifest.operation_id(),
            fixture.manifest.network(),
            fixture.manifest.account_commitment(),
            fixture.manifest.children().to_vec(),
            fixture.manifest.rounds().to_vec(),
            edges,
        )
        .unwrap()
    }

    pub(super) fn load_round_fixture(name: &str) -> ValidatedRoundFixture {
        let root = fixture_root()
            .parent()
            .unwrap()
            .join("transparent-operations")
            .join(name);
        let manifest_bytes = fs::read(root.join("manifest.json")).unwrap();
        let manifest: Value = serde_json::from_slice(&manifest_bytes).unwrap();
        assert_eq!(manifest["fixture"].as_str(), Some(name));
        let read_named = |file: &str| {
            let descriptor = &manifest["files"][file];
            let bytes = fs::read(root.join(file)).unwrap();
            assert_eq!(descriptor["bytes"].as_u64(), Some(bytes.len() as u64));
            assert_eq!(
                descriptor["sha256"].as_str(),
                Some(hex_sha256(&bytes).as_str())
            );
            bytes
        };
        let account_bytes = read_named("account.cbor");
        let request_bytes = read_named("request.cbor");
        let Message::AccountExport(export) =
            Message::decode_for_ur_type(UrMessageType::Account.as_str(), &account_bytes).unwrap()
        else {
            panic!("account export");
        };
        let Message::SigningRoundRequest(frozen_request) =
            Message::decode_for_ur_type(UrMessageType::RoundRequest.as_str(), &request_bytes)
                .unwrap()
        else {
            panic!("round request");
        };
        assert_eq!(
            frozen_request.account_commitment(),
            export.account_commitment
        );
        assert!(SigningAccountContext::from_account_export(&export).is_err());
        let current = current_account_export(NetworkId::Testnet, &PUBLIC_BIP39_VAULT_SEED);
        let context = SigningAccountContext::from_account_export(&current).unwrap();
        let request = project_round_zero(&frozen_request, &current);
        let members = request
            .children()
            .iter()
            .map(|child| {
                context
                    .validate_member(
                        SpendPolicyV2::provisional(NetworkId::Testnet),
                        child.request(),
                        SpendScopeV2::Single,
                    )
                    .unwrap()
            })
            .collect();
        ValidatedRoundFixture {
            account_commitment: current.account_commitment,
            members,
        }
    }

    #[test]
    fn actual_transparent_parent_and_independent_later_round_pass_full_checker() {
        let linked = load_round_fixture("linked-ordinary-transparent-parent-testnet");
        let independent = load_round_fixture("ordinary-transparent-external-testnet");
        assert_eq!(linked.members().len(), 2);
        assert_eq!(independent.members().len(), 1);
        assert_eq!(
            linked.account_commitment(),
            independent.account_commitment()
        );
        let validated = [
            &linked.members()[0],
            &linked.members()[1],
            &independent.members()[0],
        ];
        let children = validated
            .iter()
            .enumerate()
            .map(|(ordinal, item)| {
                LogicalManifestChild::new(
                    ordinal as u32,
                    *item.request_id(),
                    *item.request_digest(),
                )
            })
            .collect();
        let rounds = (0..3)
            .map(|ordinal| LogicalManifestRound::new(ordinal, ordinal, ordinal + 1))
            .collect();
        let edges = derive_edges(&validated);
        assert_eq!(edges.len(), 1);
        assert_eq!(edges[0].parent_pool(), PoolId::Transparent);
        let manifest = LogicalSigningManifest::new(
            LogicalOperationId::new([21; 32]),
            NetworkId::Testnet,
            linked.account_commitment(),
            children,
            rounds,
            edges,
        )
        .unwrap();
        let mut prefix = None;
        for (ordinal, item) in validated.into_iter().enumerate() {
            prefix = Some(
                check_verified_round(
                    &manifest,
                    &manifest.rounds()[ordinal],
                    prefix.as_ref(),
                    &[OrderedValidatedMember {
                        global_ordinal: ordinal as u32,
                        validated: item,
                    }],
                )
                .unwrap(),
            );
        }
        let prefix = prefix.unwrap();
        assert_eq!(prefix.next_ordinal, 3);
        assert_eq!(prefix.consumed_outputs.len(), 1);
    }

    #[test]
    fn declared_edge_omission_and_extra_fail_without_mutating_prior_prefix() {
        let fixture = load_fixture("consolidation", 3, 2);
        let first = OrderedValidatedMember {
            global_ordinal: 0,
            validated: &fixture.validated[0],
        };
        let prefix = check_verified_round(
            &fixture.manifest,
            &fixture.manifest.rounds()[0],
            None,
            &[first],
        )
        .unwrap();
        let before = prefix.clone();

        let omitted = manifest_with_edges(&fixture, fixture.manifest.edges()[1..].to_vec());
        let omitted_prefix =
            check_verified_round(&omitted, &omitted.rounds()[0], None, &[first]).unwrap();
        assert_eq!(
            check_verified_round(
                &omitted,
                &omitted.rounds()[1],
                Some(&omitted_prefix),
                &[OrderedValidatedMember {
                    global_ordinal: 1,
                    validated: &fixture.validated[1],
                }],
            ),
            Err(GraphCheckError::MissingDeclaredEdge)
        );
        assert_eq!(prefix, before);

        let mut extra_edges = fixture.manifest.edges().to_vec();
        extra_edges.push(LogicalManifestEdge::new(
            0,
            PoolId::Ironwood,
            u32::MAX,
            1,
            PoolId::Ironwood,
            u32::MAX,
        ));
        extra_edges.sort_by_key(|edge| {
            (
                edge.parent_ordinal(),
                edge.parent_pool() as u8,
                edge.parent_output_index(),
                edge.child_ordinal(),
                edge.child_pool() as u8,
                edge.child_input_index(),
            )
        });
        let extra = manifest_with_edges(&fixture, extra_edges);
        let extra_prefix =
            check_verified_round(&extra, &extra.rounds()[0], None, &[first]).unwrap();
        assert_eq!(
            check_verified_round(
                &extra,
                &extra.rounds()[1],
                Some(&extra_prefix),
                &[OrderedValidatedMember {
                    global_ordinal: 1,
                    validated: &fixture.validated[1],
                }],
            ),
            Err(GraphCheckError::ExtraDeclaredEdge)
        );

        let actual = fixture.manifest.edges()[0].clone();
        let wrong_coordinate = manifest_with_edges(
            &fixture,
            vec![LogicalManifestEdge::new(
                actual.parent_ordinal(),
                actual.parent_pool(),
                actual.parent_output_index().saturating_add(1),
                actual.child_ordinal(),
                actual.child_pool(),
                actual.child_input_index(),
            )],
        );
        let wrong_prefix = check_verified_round(
            &wrong_coordinate,
            &wrong_coordinate.rounds()[0],
            None,
            &[first],
        )
        .unwrap();
        assert_eq!(
            check_verified_round(
                &wrong_coordinate,
                &wrong_coordinate.rounds()[1],
                Some(&wrong_prefix),
                &[OrderedValidatedMember {
                    global_ordinal: 1,
                    validated: &fixture.validated[1],
                }],
            ),
            Err(GraphCheckError::MissingDeclaredEdge)
        );

        let wrong_pool = manifest_with_edges(
            &fixture,
            vec![LogicalManifestEdge::new(
                actual.parent_ordinal(),
                PoolId::Ironwood,
                actual.parent_output_index(),
                actual.child_ordinal(),
                PoolId::Ironwood,
                actual.child_input_index(),
            )],
        );
        let wrong_pool_prefix =
            check_verified_round(&wrong_pool, &wrong_pool.rounds()[0], None, &[first]).unwrap();
        assert_eq!(
            check_verified_round(
                &wrong_pool,
                &wrong_pool.rounds()[1],
                Some(&wrong_pool_prefix),
                &[OrderedValidatedMember {
                    global_ordinal: 1,
                    validated: &fixture.validated[1],
                }],
            ),
            Err(GraphCheckError::MissingDeclaredEdge)
        );
    }

    #[test]
    fn prior_transparent_scripts_are_copied_into_distinct_fallible_storage() {
        let mut prior = empty_prefix();
        prior.transparent_outputs.push(RetainedTransparentOutput {
            ordinal: 0,
            parent_effect_hash: [7; 32],
            fact: ReviewedTransparentOutput {
                action_index: 2,
                value_zat: 50,
                script_pubkey: vec![0x51, 0x21, 0x02],
                classification: TransparentOutputClassification::VerifiedChange {
                    pubkey: [3; 33],
                    scope: crate::transparent_inputs::TransparentInputScope::Internal,
                    child_index: 4,
                },
            },
        });
        let copied = copy_prior_graph(
            &prior,
            GraphGrowth {
                shielded_inputs: 0,
                shielded_outputs: 0,
                transparent_inputs: 0,
                transparent_outputs: 0,
                consumed_outputs: 0,
            },
        )
        .unwrap();
        assert_eq!(copied.transparent_outputs, prior.transparent_outputs);
        assert_ne!(
            copied.transparent_outputs[0].fact.script_pubkey.as_ptr(),
            prior.transparent_outputs[0].fact.script_pubkey.as_ptr()
        );

        let unchanged = prior.clone();
        fail_next_prior_transparent_script_copy_for_test();
        assert_eq!(
            copy_prior_graph(
                &prior,
                GraphGrowth {
                    shielded_inputs: 0,
                    shielded_outputs: 0,
                    transparent_inputs: 0,
                    transparent_outputs: 0,
                    consumed_outputs: 0,
                },
            ),
            Err(GraphCheckError::GrowthOverflow)
        );
        assert_eq!(prior, unchanged);
    }

    #[test]
    fn wrong_member_identity_network_account_and_partition_fail_closed() {
        let fixture = load_fixture("direct-canonical", 1, 0);
        let member = OrderedValidatedMember {
            global_ordinal: 0,
            validated: &fixture.validated[0],
        };
        let wrong_child = LogicalManifestChild::new(
            0,
            vault_protocol::RequestId::new([1; 32]),
            *fixture.validated[0].request_digest(),
        );
        let wrong_identity = LogicalSigningManifest::new(
            fixture.manifest.operation_id(),
            NetworkId::Testnet,
            fixture.manifest.account_commitment(),
            vec![wrong_child],
            fixture.manifest.rounds().to_vec(),
            vec![],
        )
        .unwrap();
        assert_eq!(
            check_verified_round(
                &wrong_identity,
                &wrong_identity.rounds()[0],
                None,
                &[member],
            ),
            Err(GraphCheckError::MemberIdentity)
        );

        let wrong_digest_child = LogicalManifestChild::new(
            0,
            *fixture.validated[0].request_id(),
            vault_protocol::RequestDigest::new([3; 32]),
        );
        let wrong_digest = LogicalSigningManifest::new(
            fixture.manifest.operation_id(),
            NetworkId::Testnet,
            fixture.manifest.account_commitment(),
            vec![wrong_digest_child],
            fixture.manifest.rounds().to_vec(),
            vec![],
        )
        .unwrap();
        assert_eq!(
            check_verified_round(&wrong_digest, &wrong_digest.rounds()[0], None, &[member],),
            Err(GraphCheckError::MemberIdentity)
        );

        let wrong_network = LogicalSigningManifest::new(
            fixture.manifest.operation_id(),
            NetworkId::Mainnet,
            fixture.manifest.account_commitment(),
            fixture.manifest.children().to_vec(),
            fixture.manifest.rounds().to_vec(),
            vec![],
        )
        .unwrap();
        assert_eq!(
            check_verified_round(&wrong_network, &wrong_network.rounds()[0], None, &[member],),
            Err(GraphCheckError::MemberNetwork)
        );

        let wrong_account = LogicalSigningManifest::new(
            fixture.manifest.operation_id(),
            NetworkId::Testnet,
            AccountCommitment::new([2; 32]),
            fixture.manifest.children().to_vec(),
            fixture.manifest.rounds().to_vec(),
            vec![],
        )
        .unwrap();
        assert_eq!(
            check_verified_round(&wrong_account, &wrong_account.rounds()[0], None, &[member],),
            Err(GraphCheckError::MemberAccount)
        );
        assert_eq!(
            check_verified_round(
                &fixture.manifest,
                &LogicalManifestRound::new(0, 0, 2),
                None,
                &[member],
            ),
            Err(GraphCheckError::ManifestRound)
        );

        assert_eq!(
            check_verified_round(
                &fixture.manifest,
                &fixture.manifest.rounds()[0],
                None,
                &[OrderedValidatedMember {
                    global_ordinal: 1,
                    validated: &fixture.validated[0],
                }],
            ),
            Err(GraphCheckError::MemberOrder)
        );

        let mut prefix = empty_prefix();
        prefix.next_ordinal = 0;
        assert_eq!(
            check_verified_round(
                &fixture.manifest,
                &fixture.manifest.rounds()[0],
                Some(&prefix),
                &[member],
            ),
            Err(GraphCheckError::PrefixIdentity)
        );
    }
}
