//! Derives dependencies from verified facts in one independent request.
use crate::{
    ReviewNetwork,
    spend::{OutputRole, ReviewPool, ValidatedSpend},
    transparent_inputs::{ReviewedTransparentInput, ReviewedTransparentOutput},
};
use vault_protocol::{
    NetworkId, PoolId, signing_limits::MAX_INTERMEDIATES, signing_round::SigningRoundRequest,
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
    pub(crate) role: Option<OutputRole>,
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

/// Verified facts for the current request only; no retained prefix or authority.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct VerifiedGraphFacts {
    pub(crate) shielded_inputs: Vec<RetainedShieldedInput>,
    pub(crate) shielded_outputs: Vec<RetainedShieldedOutput>,
    pub(crate) transparent_inputs: Vec<RetainedTransparentInput>,
    pub(crate) transparent_outputs: Vec<RetainedTransparentOutput>,
    pub(crate) consumed_outputs: Vec<OutputCoordinate>,
}

#[derive(Clone, Copy)]
pub(crate) struct OrderedValidatedMember<'a> {
    pub(crate) ordinal: u32,
    pub(crate) validated: &'a ValidatedSpend,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) struct EdgeCoordinate {
    pub(crate) parent_ordinal: u32,
    pub(crate) parent_pool: u8,
    pub(crate) parent_output_index: u32,
    pub(crate) child_ordinal: u32,
    pub(crate) child_pool: u8,
    pub(crate) child_input_index: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum GraphCheckError {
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
    GrowthOverflow,
}

pub(crate) fn check_verified_request(
    request: &SigningRoundRequest,
    members: &[OrderedValidatedMember<'_>],
    max_facts: usize,
) -> Result<(VerifiedGraphFacts, Vec<EdgeCoordinate>), GraphCheckError> {
    if members.len() != request.children().len() {
        return Err(GraphCheckError::MemberCount);
    }
    let mut graph = VerifiedGraphFacts {
        shielded_inputs: Vec::new(),
        shielded_outputs: Vec::new(),
        transparent_inputs: Vec::new(),
        transparent_outputs: Vec::new(),
        consumed_outputs: Vec::new(),
    };
    let counts = members.iter().try_fold([0usize; 4], |mut sum, member| {
        let facts = member.validated.verified_facts();
        let values = [
            facts.shielded_inputs().len(),
            facts.shielded_outputs().len(),
            facts.transparent_inputs().len(),
            facts.transparent_outputs().len(),
        ];
        for (sum, value) in sum.iter_mut().zip(values) {
            *sum = sum
                .checked_add(value)
                .ok_or(GraphCheckError::GrowthOverflow)?;
        }
        Ok::<_, GraphCheckError>(sum)
    })?;
    if counts
        .iter()
        .try_fold(0usize, |sum, value| sum.checked_add(*value))
        .is_none_or(|sum| sum > max_facts)
    {
        return Err(GraphCheckError::GrowthOverflow);
    }
    graph
        .shielded_inputs
        .try_reserve_exact(counts[0])
        .map_err(|_| GraphCheckError::GrowthOverflow)?;
    graph
        .shielded_outputs
        .try_reserve_exact(counts[1])
        .map_err(|_| GraphCheckError::GrowthOverflow)?;
    graph
        .transparent_inputs
        .try_reserve_exact(counts[2])
        .map_err(|_| GraphCheckError::GrowthOverflow)?;
    graph
        .transparent_outputs
        .try_reserve_exact(counts[3])
        .map_err(|_| GraphCheckError::GrowthOverflow)?;
    graph
        .consumed_outputs
        .try_reserve_exact(
            counts[0]
                .checked_add(counts[2])
                .ok_or(GraphCheckError::GrowthOverflow)?,
        )
        .map_err(|_| GraphCheckError::GrowthOverflow)?;
    for (ordinal, (member, child)) in members.iter().zip(request.children()).enumerate() {
        if member.ordinal as usize != ordinal || child.ordinal() as usize != ordinal {
            return Err(GraphCheckError::MemberOrder);
        }
        if *member.validated.request_id() != child.request().request_id
            || *member.validated.request_digest() != child.request().request_digest
        {
            return Err(GraphCheckError::MemberIdentity);
        }
        if review_network(member.validated.review().network) != Some(request.network()) {
            return Err(GraphCheckError::MemberNetwork);
        }
        if member.validated.account_commitment() != request.account_commitment() {
            return Err(GraphCheckError::MemberAccount);
        }
        append_member(&mut graph, member.ordinal, member.validated)?;
    }
    validate_unique_inputs(&graph)?;
    let edges = actual_edges_for_request(&graph, members.len() as u32)?;
    for edge in &edges {
        let coordinate = OutputCoordinate {
            ordinal: edge.parent_ordinal,
            pool: edge.parent_pool,
            action_index: edge.parent_output_index,
        };
        if graph.consumed_outputs.contains(&coordinate) {
            return Err(GraphCheckError::DuplicateConsumption);
        }
        graph.consumed_outputs.push(coordinate);
    }
    Ok((graph, edges))
}
fn review_network(network: ReviewNetwork) -> Option<NetworkId> {
    match network {
        ReviewNetwork::Mainnet => Some(NetworkId::Mainnet),
        ReviewNetwork::Testnet => Some(NetworkId::Testnet),
    }
}
fn pool_id(pool: ReviewPool) -> PoolId {
    match pool {
        ReviewPool::Transparent => PoolId::Transparent,
        ReviewPool::Sapling => PoolId::Sapling,
        ReviewPool::Orchard => PoolId::Orchard,
        ReviewPool::Ironwood => PoolId::Ironwood,
    }
}
fn append_member(
    next: &mut VerifiedGraphFacts,
    ordinal: u32,
    validated: &ValidatedSpend,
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

fn validate_unique_inputs(facts: &VerifiedGraphFacts) -> Result<(), GraphCheckError> {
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

fn push_verified_edge(
    edges: &mut Vec<EdgeCoordinate>,
    edge: EdgeCoordinate,
) -> Result<(), GraphCheckError> {
    if edges.contains(&edge) {
        return Err(GraphCheckError::AmbiguousDependency);
    }
    // Each matched edge contributes one intermediate to the shared round review.
    if edges.len() >= MAX_INTERMEDIATES {
        return Err(GraphCheckError::GrowthOverflow);
    }
    edges.push(edge);
    Ok(())
}

fn actual_edges_for_request(
    facts: &VerifiedGraphFacts,
    member_count: u32,
) -> Result<Vec<EdgeCoordinate>, GraphCheckError> {
    let current_inputs = facts
        .shielded_inputs
        .iter()
        .filter(|input| input.ordinal < member_count)
        .count()
        .checked_add(
            facts
                .transparent_inputs
                .iter()
                .filter(|input| input.ordinal < member_count)
                .count(),
        )
        .ok_or(GraphCheckError::GrowthOverflow)?;
    let mut edges = Vec::new();
    edges
        .try_reserve_exact(current_inputs.min(MAX_INTERMEDIATES))
        .map_err(|_| GraphCheckError::GrowthOverflow)?;
    for input in facts
        .shielded_inputs
        .iter()
        .filter(|input| input.ordinal < member_count)
    {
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
                    Some(OutputRole::OwnedExternalPayment | OutputRole::OwnedInternal)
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
            push_verified_edge(&mut edges, edge)?;
        }
    }

    for input in facts
        .transparent_inputs
        .iter()
        .filter(|input| input.ordinal < member_count)
    {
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
            push_verified_edge(&mut edges, edge)?;
        }
    }

    // A later output matching any earlier required input is a backwards
    // relation within the independently verified request.
    for output in facts
        .shielded_outputs
        .iter()
        .filter(|output| output.ordinal < member_count)
    {
        if facts.shielded_inputs.iter().any(|input| {
            input.ordinal < output.ordinal
                && input.pool == output.pool
                && input.note_commitment == output.note_commitment
        }) {
            return Err(GraphCheckError::BackwardDependency);
        }
    }
    for output in facts
        .transparent_outputs
        .iter()
        .filter(|output| output.ordinal < member_count)
    {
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

#[cfg(test)]
mod tests {
    use super::*;
    use crate::transparent_inputs::TransparentOutputClassification;
    fn empty_prefix() -> VerifiedGraphFacts {
        VerifiedGraphFacts {
            shielded_inputs: vec![],
            shielded_outputs: vec![],
            transparent_inputs: vec![],
            transparent_outputs: vec![],
            consumed_outputs: vec![],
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
            role: Some(OutputRole::OwnedInternal),
            note_commitment: [cmx; 32],
        }
    }
    #[test]
    fn intermediate_limit_counts_matched_edges_across_pools_only() {
        let mut facts = empty_prefix();
        for index in 0..65u8 {
            let pool = if index < 32 {
                PoolId::Orchard
            } else {
                PoolId::Ironwood
            };
            let parent = u32::from(index >= 32);
            let action = u32::from(if parent == 0 { index } else { index - 32 });
            facts
                .shielded_inputs
                .push(shielded_input(parent + 2, pool, action, index));
            facts
                .shielded_outputs
                .push(shielded_output(parent, pool, action, index));
        }
        validate_unique_inputs(&facts).unwrap();
        assert_eq!(
            actual_edges_for_request(&facts, 4),
            Err(GraphCheckError::GrowthOverflow)
        );

        // The remaining inputs are still present but have no in-request parent.
        for count in [64, 63, 0] {
            facts.shielded_outputs.truncate(count);
            assert_eq!(actual_edges_for_request(&facts, 4).unwrap().len(), count);
        }
    }

    #[test]
    fn child_traversal_does_not_depend_on_input_traversal_order() {
        let mut facts = empty_prefix();
        facts.shielded_outputs.extend([
            shielded_output(0, PoolId::Orchard, 5, 1),
            shielded_output(1, PoolId::Ironwood, 1, 2),
        ]);
        facts.shielded_inputs.extend([
            shielded_input(2, PoolId::Ironwood, 9, 2),
            shielded_input(2, PoolId::Orchard, 3, 1),
        ]);
        let edges = actual_edges_for_request(&facts, 3).unwrap();
        assert_eq!(edges.len(), 2);
        assert_eq!(edges.first().unwrap().parent_ordinal, 0);
    }
    #[test]
    fn zero_padding_ambiguity_and_backwards_relations_fail_closed() {
        let round = 2;
        let mut zero = empty_prefix();
        zero.shielded_outputs
            .push(shielded_output(0, PoolId::Orchard, 0, 1));
        zero.shielded_outputs[0].value_zat = 0;
        zero.shielded_outputs[0].receiver = None;
        zero.shielded_outputs[0].role = None;
        zero.shielded_inputs
            .push(shielded_input(1, PoolId::Orchard, 0, 1));
        assert_eq!(
            actual_edges_for_request(&zero, round),
            Err(GraphCheckError::InvalidDependencyFacts)
        );

        let mut ambiguous = zero.clone();
        ambiguous.shielded_outputs.clear();
        ambiguous.shielded_outputs.extend([
            shielded_output(0, PoolId::Orchard, 0, 1),
            shielded_output(0, PoolId::Orchard, 1, 1),
        ]);
        assert_eq!(
            actual_edges_for_request(&ambiguous, round),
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
            actual_edges_for_request(&backwards, round),
            Err(GraphCheckError::BackwardDependency)
        );
    }
    #[test]
    fn duplicate_nullifier_is_rejected_across_members() {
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
        let edges = actual_edges_for_request(&facts, 2).unwrap();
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
            actual_edges_for_request(&facts, 2),
            Err(GraphCheckError::InvalidDependencyFacts)
        );
    }
}
