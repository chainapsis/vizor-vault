//! Bounded voting facts retained by the existing signing-round prefix owner.
//! No decoder, custody, approval, signing or publication authority lives here.

use super::{GovernanceReview, NOTE_SLOTS, ValidatedVotingDelegation};
use crate::signing_round_verification::{SigningRoundLimits, SigningRoundPrepareError as Error};
use minicbor::{Encoder, encode::Write};
use sha2::{Digest, Sha256};
use vault_protocol::logical_manifest::{LogicalManifestRound, LogicalSigningManifest};

const DOMAIN: &[u8] = b"zcash-offline-signer/voting-delegation-prefix/v1\0";
const FACTS_PER_MEMBER: usize = NOTE_SLOTS + 3;

#[derive(Debug, PartialEq, Eq)]
struct VotingIdentity {
    round_id: [u8; 32],
    round_name: String,
    snapshot_height: u32,
    hotkey_receiver: [u8; 43],
    branch: u32,
}
impl VotingIdentity {
    fn matches(&self, review: &GovernanceReview) -> bool {
        self.round_id == review.round_id
            && self.round_name == review.round_name
            && self.snapshot_height == review.snapshot_height
            && self.hotkey_receiver == review.hotkey_receiver
            && self.branch == review.consensus_branch_id
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct RetainedVotingMember {
    ordinal: u32,
    request_id: [u8; 32],
    request_digest: [u8; 32],
    review_hash: [u8; 32],
    effect_hash: [u8; 32],
    sighash: [u8; 32],
    context_digest: [u8; 32],
    raw_amount_zat: u64,
    delegated_amount_zat: u64,
    ballots: u64,
    context_bytes: usize,
    review_bytes: usize,
    commitments: [[u8; 32]; NOTE_SLOTS + 1],
    nullifiers: [[u8; 32]; NOTE_SLOTS + 1],
}
impl RetainedVotingMember {
    fn new(ordinal: u32, member: &ValidatedVotingDelegation) -> Self {
        let review = member.review();
        let mut commitments = [[0; 32]; NOTE_SLOTS + 1];
        let mut nullifiers = [[0; 32]; NOTE_SLOTS + 1];
        commitments[..NOTE_SLOTS].copy_from_slice(&member.bindings().commitments);
        nullifiers[..NOTE_SLOTS].copy_from_slice(&member.bindings().nullifiers);
        (commitments[NOTE_SLOTS], nullifiers[NOTE_SLOTS]) = member.synthetic_fact();
        Self {
            ordinal,
            request_id: review.request_id,
            request_digest: review.request_digest,
            review_hash: *member.review_hash().as_bytes(),
            effect_hash: review.effect_hash,
            sighash: review.shielded_sighash,
            context_digest: review.context_digest,
            raw_amount_zat: review.raw_amount_zat,
            delegated_amount_zat: review.delegated_amount_zat,
            ballots: review.ballot_count,
            context_bytes: member.context_bytes(),
            review_bytes: member.review_bytes(),
            commitments,
            nullifiers,
        }
    }
}

#[derive(Debug, PartialEq, Eq)]
pub(crate) struct ComputedVotingPrefix {
    manifest: Vec<u8>,
    identity: VotingIdentity,
    members: Vec<RetainedVotingMember>,
    accepted_round: u32,
    next_ordinal: u32,
    canonical: Vec<u8>,
    digest: [u8; 32],
}
impl ComputedVotingPrefix {
    pub(crate) fn digest(&self) -> [u8; 32] {
        self.digest
    }
    #[cfg(feature = "native-vault")]
    pub(crate) fn canonical_cbor(&self) -> &[u8] {
        &self.canonical
    }
    pub(crate) fn accepted_round_index(&self) -> u32 {
        self.accepted_round
    }
    pub(crate) fn next_ordinal(&self) -> u32 {
        self.next_ordinal
    }
}

pub(crate) fn compute_voting_prefix(
    manifest: &LogicalSigningManifest,
    round: &LogicalManifestRound,
    prior: Option<&ComputedVotingPrefix>,
    current: &[(u32, &ValidatedVotingDelegation)],
    limits: &SigningRoundLimits,
) -> Result<ComputedVotingPrefix, Error> {
    if !manifest.edges().is_empty()
        || current.is_empty()
        || current.len() != (round.end_ordinal_exclusive() - round.start_ordinal()) as usize
    {
        return Err(Error::Graph);
    }
    let prior_members = prior.map_or(&[][..], |value| value.members.as_slice());
    let count = prior_members
        .len()
        .checked_add(current.len())
        .ok_or(Error::Arithmetic)?;
    if count > limits.max_members
        || count
            .checked_mul(FACTS_PER_MEMBER)
            .ok_or(Error::Arithmetic)?
            > limits.max_facts
    {
        return Err(Error::ResourceLimit);
    }
    let manifest_bytes = manifest
        .encode_bounded(limits.max_prefix_bytes)
        .map_err(|_| Error::ResourceLimit)?;
    let reference = current[0].1.review();
    if let Some(prior) = prior {
        if prior.manifest != manifest_bytes
            || !prior.identity.matches(reference)
            || prior.accepted_round.checked_add(1) != Some(round.round_index())
            || prior.next_ordinal != round.start_ordinal()
        {
            return Err(Error::Binding);
        }
    } else if round.round_index() != 0 || round.start_ordinal() != 0 {
        return Err(Error::Binding);
    }
    for (index, (ordinal, member)) in current.iter().enumerate() {
        let review = member.review();
        if *ordinal
            != round
                .start_ordinal()
                .checked_add(u32::try_from(index).map_err(|_| Error::Arithmetic)?)
                .ok_or(Error::Arithmetic)?
            || review.round_id != reference.round_id
            || review.round_name != reference.round_name
            || review.snapshot_height != reference.snapshot_height
            || review.hotkey_receiver != reference.hotkey_receiver
            || review.consensus_branch_id != reference.consensus_branch_id
            || member.account_commitment() != &manifest.account_commitment()
            || review.network != manifest.network().into()
        {
            return Err(Error::Binding);
        }
        let expected = manifest
            .children()
            .get(*ordinal as usize)
            .ok_or(Error::Binding)?;
        if expected.request_id() != *member.request_id()
            || expected.request_digest() != *member.request_digest()
        {
            return Err(Error::Binding);
        }
        let retained = RetainedVotingMember::new(*ordinal, member);
        for position in 0..retained.commitments.len() {
            if retained.commitments[..position].contains(&retained.commitments[position])
                || retained.nullifiers[..position].contains(&retained.nullifiers[position])
                || prior_members.iter().any(|old| {
                    old.commitments.contains(&retained.commitments[position])
                        || old.nullifiers.contains(&retained.nullifiers[position])
                })
                || current[..index].iter().any(|(ordinal, old)| {
                    let old = RetainedVotingMember::new(*ordinal, old);
                    old.commitments.contains(&retained.commitments[position])
                        || old.nullifiers.contains(&retained.nullifiers[position])
                })
            {
                return Err(Error::Graph);
            }
        }
    }
    let retained_bytes = prior_members
        .iter()
        .copied()
        .chain(
            current
                .iter()
                .map(|(ordinal, member)| RetainedVotingMember::new(*ordinal, member)),
        )
        .try_fold(0usize, |sum, member| {
            sum.checked_add(member.context_bytes)?
                .checked_add(member.review_bytes)?
                .checked_add(std::mem::size_of::<RetainedVotingMember>())
        })
        .ok_or(Error::Arithmetic)?;
    if retained_bytes > limits.max_review_bytes {
        return Err(Error::ResourceLimit);
    }
    let mut counter = Counter {
        length: 0,
        bound: limits.max_prefix_bytes,
    };
    encode(
        &mut Encoder::new(&mut counter),
        &manifest_bytes,
        round,
        reference,
        prior_members,
        current,
    )?;
    if counter
        .length
        .checked_add(retained_bytes)
        .ok_or(Error::Arithmetic)?
        > limits.max_review_bytes
    {
        return Err(Error::ResourceLimit);
    }
    // All cumulative counts and byte costs are checked before retained growth.
    let mut members = Vec::new();
    members
        .try_reserve_exact(count)
        .map_err(|_| Error::ResourceLimit)?;
    members.extend_from_slice(prior_members);
    members.extend(
        current
            .iter()
            .map(|(ordinal, member)| RetainedVotingMember::new(*ordinal, member)),
    );
    let mut canonical = Vec::new();
    canonical
        .try_reserve_exact(counter.length)
        .map_err(|_| Error::ResourceLimit)?;
    encode(
        &mut Encoder::new(&mut canonical),
        &manifest_bytes,
        round,
        reference,
        prior_members,
        current,
    )?;
    if canonical.len() != counter.length {
        return Err(Error::Binding);
    }
    let mut hash = Sha256::new();
    hash.update(DOMAIN);
    hash.update(&canonical);
    Ok(ComputedVotingPrefix {
        manifest: manifest_bytes,
        identity: VotingIdentity {
            round_id: reference.round_id,
            round_name: reference.round_name.clone(),
            snapshot_height: reference.snapshot_height,
            hotkey_receiver: reference.hotkey_receiver,
            branch: reference.consensus_branch_id,
        },
        members,
        accepted_round: round.round_index(),
        next_ordinal: round.end_ordinal_exclusive(),
        canonical,
        digest: hash.finalize().into(),
    })
}

struct Counter {
    length: usize,
    bound: usize,
}
impl Write for &mut Counter {
    type Error = ();
    fn write_all(&mut self, bytes: &[u8]) -> Result<(), ()> {
        self.length = self
            .length
            .checked_add(bytes.len())
            .filter(|length| *length <= self.bound)
            .ok_or(())?;
        Ok(())
    }
}

fn encode<W: Write>(
    e: &mut Encoder<W>,
    manifest: &[u8],
    round: &LogicalManifestRound,
    review: &GovernanceReview,
    prior: &[RetainedVotingMember],
    current: &[(u32, &ValidatedVotingDelegation)],
) -> Result<(), Error> {
    e.array(10)
        .and_then(|e| e.u8(1))
        .and_then(|e| e.str("voting_delegation"))
        .and_then(|e| e.bytes(manifest))
        .and_then(|e| e.u32(round.round_index()))
        .and_then(|e| e.u32(round.end_ordinal_exclusive()))
        .and_then(|e| e.bytes(&review.round_id))
        .and_then(|e| e.str(&review.round_name))
        .and_then(|e| e.u32(review.snapshot_height))
        .and_then(|e| e.bytes(&review.hotkey_receiver))
        .and_then(|e| e.array((prior.len() + current.len()) as u64))
        .map_err(|_| Error::ResourceLimit)?;
    for member in prior.iter().copied().chain(
        current
            .iter()
            .map(|(ordinal, member)| RetainedVotingMember::new(*ordinal, member)),
    ) {
        e.array(14)
            .and_then(|e| e.u32(member.ordinal))
            .and_then(|e| e.bytes(&member.request_id))
            .and_then(|e| e.bytes(&member.request_digest))
            .and_then(|e| e.bytes(&member.review_hash))
            .and_then(|e| e.bytes(&member.effect_hash))
            .and_then(|e| e.bytes(&member.sighash))
            .and_then(|e| e.bytes(&member.context_digest))
            .and_then(|e| e.u64(member.raw_amount_zat))
            .and_then(|e| e.u64(member.delegated_amount_zat))
            .and_then(|e| e.u64(member.ballots))
            .and_then(|e| e.u64(member.context_bytes as u64))
            .and_then(|e| e.u64(member.review_bytes as u64))
            .and_then(|e| e.array(2))
            .and_then(|e| e.u8(vault_protocol::PoolId::Ironwood as u8))
            .and_then(|e| e.u32(0))
            .and_then(|e| e.array((NOTE_SLOTS + 1) as u64))
            .map_err(|_| Error::ResourceLimit)?;
        for (cmx, nf) in member.commitments.iter().zip(member.nullifiers) {
            e.array(2)
                .and_then(|e| e.bytes(cmx))
                .and_then(|e| e.bytes(&nf))
                .map_err(|_| Error::ResourceLimit)?;
        }
    }
    Ok(())
}
