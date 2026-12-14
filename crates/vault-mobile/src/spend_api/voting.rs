//! Typed public review projection. Real openings and raw context never enter it.
use super::*;
use vault_core::{
    governance::{BALLOT_DIVISOR, GovernanceReview, MAX_MONEY},
    signing_round_verification::{SigningMemberReview, SigningRoundVotingReview},
};

const MAX_VOTING_ADDRESS_BYTES: usize = 128;
const MAX_VOTING_BALLOTS: u64 = MAX_MONEY / BALLOT_DIVISOR;

#[derive(Serialize)]
struct VotingMemberJson<'a> {
    #[serde(skip)]
    source: &'a GovernanceReview,
    schema_version: u8,
    request_id: HexBytes<'a>,
    request_digest: HexBytes<'a>,
    review_hash: OwnedHex32,
    network: &'static str,
    account_commitment: HexBytes<'a>,
    consensus_branch_id: u32,
    round_id: HexBytes<'a>,
    round_name: &'a str,
    snapshot_height: u32,
    raw_amount_zat: u64,
    delegated_amount_zat: u64,
    ballot_count: u64,
    hotkey_address: &'a str,
    hotkey_receiver: HexBytes<'a>,
    effect_hash: HexBytes<'a>,
    shielded_sighash: HexBytes<'a>,
    context_digest: HexBytes<'a>,
    required_signatures: [RoundSignatureJson; 1],
}
impl<'a> VotingMemberJson<'a> {
    fn new(review: &'a GovernanceReview, hash: [u8; 32]) -> Self {
        Self {
            source: review,
            schema_version: 2,
            request_id: HexBytes(&review.request_id),
            request_digest: HexBytes(&review.request_digest),
            review_hash: OwnedHex32(hash),
            network: match review.network {
                vault_core::ReviewNetwork::Mainnet => "mainnet",
                vault_core::ReviewNetwork::Testnet => "testnet",
            },
            account_commitment: HexBytes(&review.account_commitment),
            consensus_branch_id: review.consensus_branch_id,
            round_id: HexBytes(&review.round_id),
            round_name: &review.round_name,
            snapshot_height: review.snapshot_height,
            raw_amount_zat: review.raw_amount_zat,
            delegated_amount_zat: review.delegated_amount_zat,
            ballot_count: review.ballot_count,
            hotkey_address: &review.hotkey_address,
            hotkey_receiver: HexBytes(&review.hotkey_receiver),
            effect_hash: HexBytes(&review.effect_hash),
            shielded_sighash: HexBytes(&review.shielded_sighash),
            context_digest: HexBytes(&review.context_digest),
            required_signatures: [RoundSignatureJson {
                pool: "ironwood",
                action_index: 0,
            }],
        }
    }
}
#[derive(Serialize)]
struct VotingMemberEnvelope<'a> {
    global_ordinal: u32,
    review: VotingMemberJson<'a>,
}
#[derive(Serialize)]
struct VotingContent<'a> {
    round_id: HexBytes<'a>,
    round_name: &'a str,
    snapshot_height: u32,
    hotkey_address: &'a str,
    hotkey_receiver: HexBytes<'a>,
    raw_amount_zat: u64,
    delegated_amount_zat: u64,
    ballot_count: u64,
    members: &'a [VotingMemberEnvelope<'a>],
}

pub(super) fn encode_voting_round_review_json<'a>(
    facts: RoundReviewProjectionFacts<'a>,
    members: impl ExactSizeIterator<Item = (u32, SigningMemberReview<'a>, vault_protocol::ReviewHash)>,
    cap: usize,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    let voting = facts.voting.ok_or(VaultNativeStatus::BindingMismatch)?;
    if members.len() == 0
        || members.len() > 64
        || facts.fee_zat != 0
        || facts.total_leaving_zat != 0
        || !facts.pools.is_empty()
        || !facts.verified_intermediates.is_empty()
    {
        return Err(VaultNativeStatus::BindingMismatch);
    }
    let mut projected = Vec::new();
    projected
        .try_reserve_exact(members.len())
        .map_err(|_| VaultNativeStatus::ResourceLimit)?;
    for (ordinal, member, hash) in members {
        let SigningMemberReview::VotingDelegation(review) = member else {
            return Err(VaultNativeStatus::BindingMismatch);
        };
        projected.push(VotingMemberEnvelope {
            global_ordinal: ordinal,
            review: VotingMemberJson::new(review, *hash.as_bytes()),
        });
    }
    let wrapper = RoundReviewJson {
        schema_version: 2,
        profile: "signing_round_v1",
        purpose: "voting_delegation",
        operation_id: HexBytes(facts.operation_id),
        manifest_digest: HexBytes(facts.manifest_digest),
        round_index: facts.round_index,
        round_count: facts.round_count,
        first_ordinal: facts.first_ordinal,
        end_ordinal: facts.end_ordinal,
        expected_prefix_digest: facts.expected_prefix_digest.map(|value| HexBytes(value)),
        projected_prefix_digest: HexBytes(facts.projected_prefix_digest),
        final_round: facts.final_round,
        review_binding: HexBytes(facts.review_binding),
        projected_response_geometry: RoundResponseGeometryJson {
            canonical_bytes: facts.projected_response_canonical_bytes,
            fragment_count: facts.projected_response_fragment_count,
            max_qr_side: None,
            qr_payload_bytes: None,
        },
        content: VotingContent {
            round_id: HexBytes(&voting.round_id),
            round_name: &voting.round_name,
            snapshot_height: voting.snapshot_height,
            hotkey_address: &voting.hotkey_address,
            hotkey_receiver: HexBytes(&voting.hotkey_receiver),
            raw_amount_zat: voting.raw_amount_zat,
            delegated_amount_zat: voting.delegated_amount_zat,
            ballot_count: voting.ballot_count,
            members: &projected,
        },
    };
    let bytes = serialize_round_review_json(&wrapper, cap)?;
    #[cfg(test)]
    let bytes = mutate_round_projection_for_test(bytes);
    strict_voting_review(&bytes, &projected, &facts, voting)?;
    Ok(bytes)
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct StrictVotingMember {
    schema_version: u8,
    request_id: String,
    request_digest: String,
    review_hash: String,
    network: JsonNetwork,
    account_commitment: String,
    consensus_branch_id: u32,
    round_id: String,
    round_name: String,
    snapshot_height: u32,
    raw_amount_zat: u64,
    delegated_amount_zat: u64,
    ballot_count: u64,
    hotkey_address: String,
    hotkey_receiver: String,
    effect_hash: String,
    shielded_sighash: String,
    context_digest: String,
    required_signatures: Vec<JsonSignature>,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct StrictVotingEnvelope {
    global_ordinal: u32,
    review: StrictVotingMember,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct StrictVotingContent {
    round_id: String,
    round_name: String,
    snapshot_height: u32,
    hotkey_address: String,
    hotkey_receiver: String,
    raw_amount_zat: u64,
    delegated_amount_zat: u64,
    ballot_count: u64,
    members: Vec<StrictVotingEnvelope>,
}

fn valid_voting_amounts(raw: u64, delegated: u64, ballots: u64) -> bool {
    raw <= MAX_MONEY
        && delegated <= MAX_MONEY
        && (1..=MAX_VOTING_BALLOTS).contains(&ballots)
        && ballots.checked_mul(BALLOT_DIVISOR) == Some(delegated)
}

fn strict_voting_review(
    bytes: &[u8],
    expected: &[VotingMemberEnvelope<'_>],
    facts: &RoundReviewProjectionFacts<'_>,
    voting: &SigningRoundVotingReview,
) -> Result<(), VaultNativeStatus> {
    let envelope = decode_round_envelope(bytes, facts, "voting_delegation")?;
    let content: StrictVotingContent =
        serde_json::from_value(envelope.content).map_err(|_| VaultNativeStatus::BindingMismatch)?;
    if content.hotkey_address.is_empty()
        || content.hotkey_address.len() > MAX_VOTING_ADDRESS_BYTES
        || !valid_voting_amounts(
            content.raw_amount_zat,
            content.delegated_amount_zat,
            content.ballot_count,
        )
        || content.round_id != hex::encode(voting.round_id)
        || content.round_name != voting.round_name
        || content.snapshot_height != voting.snapshot_height
        || content.hotkey_address != voting.hotkey_address
        || content.hotkey_receiver != hex::encode(voting.hotkey_receiver)
        || content.raw_amount_zat != voting.raw_amount_zat
        || content.delegated_amount_zat != voting.delegated_amount_zat
        || content.ballot_count != voting.ballot_count
        || content.members.len() != expected.len()
        || content.members.len()
            != usize::try_from(facts.end_ordinal - facts.first_ordinal)
                .map_err(|_| VaultNativeStatus::BindingMismatch)?
    {
        return Err(VaultNativeStatus::BindingMismatch);
    }
    let mut raw_sum = 0u64;
    let mut delegated_sum = 0u64;
    let mut ballot_sum = 0u64;
    for (index, (actual, expected)) in content.members.iter().zip(expected).enumerate() {
        let r = &actual.review;
        let e = expected.review.source;
        if r.hotkey_address.is_empty()
            || r.hotkey_address.len() > MAX_VOTING_ADDRESS_BYTES
            || !valid_voting_amounts(r.raw_amount_zat, r.delegated_amount_zat, r.ballot_count)
            || r.raw_amount_zat / BALLOT_DIVISOR != r.ballot_count
            || actual.global_ordinal
                != facts
                    .first_ordinal
                    .checked_add(index as u32)
                    .ok_or(VaultNativeStatus::BindingMismatch)?
            || actual.global_ordinal != expected.global_ordinal
            || r.schema_version != 2
            || r.request_id != hex::encode(e.request_id)
            || r.request_digest != hex::encode(e.request_digest)
            || r.review_hash != hex::encode(expected.review.review_hash.0)
            || r.network
                != match e.network {
                    vault_core::ReviewNetwork::Mainnet => JsonNetwork::Mainnet,
                    vault_core::ReviewNetwork::Testnet => JsonNetwork::Testnet,
                }
            || r.account_commitment != hex::encode(e.account_commitment)
            || r.consensus_branch_id != e.consensus_branch_id
            || r.round_id != hex::encode(e.round_id)
            || r.round_name != e.round_name
            || r.snapshot_height != e.snapshot_height
            || r.hotkey_address != e.hotkey_address
            || r.hotkey_receiver != hex::encode(e.hotkey_receiver)
            || r.raw_amount_zat != e.raw_amount_zat
            || r.delegated_amount_zat != e.delegated_amount_zat
            || r.ballot_count != e.ballot_count
            || r.effect_hash != hex::encode(e.effect_hash)
            || r.shielded_sighash != hex::encode(e.shielded_sighash)
            || r.context_digest != hex::encode(e.context_digest)
            || r.required_signatures.len() != 1
            || r.required_signatures[0].pool != JsonPool::Ironwood
            || r.required_signatures[0].action_index != 0
        {
            return Err(VaultNativeStatus::BindingMismatch);
        }
        raw_sum = raw_sum
            .checked_add(r.raw_amount_zat)
            .filter(|sum| *sum <= MAX_MONEY)
            .ok_or(VaultNativeStatus::BindingMismatch)?;
        delegated_sum = delegated_sum
            .checked_add(r.delegated_amount_zat)
            .filter(|sum| *sum <= MAX_MONEY)
            .ok_or(VaultNativeStatus::BindingMismatch)?;
        ballot_sum = ballot_sum
            .checked_add(r.ballot_count)
            .filter(|sum| *sum <= MAX_VOTING_BALLOTS)
            .ok_or(VaultNativeStatus::BindingMismatch)?;
    }
    if raw_sum != content.raw_amount_zat
        || delegated_sum != content.delegated_amount_zat
        || ballot_sum != content.ballot_count
    {
        return Err(VaultNativeStatus::BindingMismatch);
    }
    Ok(())
}

#[cfg(test)]
#[path = "voting_tests.rs"]
mod tests;
