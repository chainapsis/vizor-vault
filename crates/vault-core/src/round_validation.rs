//! Immutable validation data shared with the native store owner.
//!
//! These values carry no credential, read grant, approval or signing authority.

use std::{collections::BTreeSet, sync::Arc};

use vault_protocol::{
    ReviewHash, SaplingProofKeyScope, SigningRequest,
    logical_manifest::{LogicalManifestDigest, LogicalManifestRound, LogicalSigningManifest},
    signing_round::SigningRoundRequest,
};

use crate::{
    governance::ValidatedVotingDelegation,
    signing_account::SigningAccountContext,
    signing_member::{MemberError, SigningMemberRef, ValidatedSigningMember},
    signing_round_verification::{
        ComputedPurposePrefix, PreparedRoundState, RoundPrefixState, SigningMemberReview,
        SigningPurpose, SigningRoundLimits, SigningRoundPrepareError, SigningRoundProjectionError,
        SigningRoundResponseProjection, SigningRoundReview, map_member_prepare_error,
    },
    spend::{SignatureLocation, SpendPolicy, ValidatedSpend},
};

/// One validator-owned member. Construction and its concrete variant stay private.
pub struct ValidatedMember {
    pub(crate) inner: ValidatedSigningMember,
}

impl ValidatedMember {
    pub(crate) fn validate(
        context: &SigningAccountContext,
        policy: SpendPolicy,
        request: &SigningRequest,
    ) -> Result<Self, MemberError> {
        ValidatedSigningMember::validate(context, policy, request).map(|inner| Self { inner })
    }

    pub fn purpose(&self) -> SigningPurpose {
        self.inner.purpose()
    }

    pub fn review(&self) -> SigningMemberReview<'_> {
        self.inner.review()
    }

    pub fn review_hash(&self) -> &ReviewHash {
        self.inner.review_hash()
    }

    pub fn required_signatures(&self) -> &[SignatureLocation] {
        self.inner.required_signatures()
    }

    pub fn canonical_review_bytes(&self) -> Result<Vec<u8>, SigningRoundProjectionError> {
        self.inner
            .canonical_review_bytes()
            .map_err(|_| SigningRoundProjectionError::Protocol)
    }

    pub fn fact_count(&self) -> Option<usize> {
        self.inner.fact_count()
    }

    pub fn resource_bytes(&self) -> Option<usize> {
        self.inner.resource_bytes()
    }

    pub fn sapling_scopes(
        &self,
    ) -> Result<BTreeSet<SaplingProofKeyScope>, SigningRoundPrepareError> {
        self.inner
            .sapling_scopes()
            .map(|scopes| scopes.into_iter().map(|scope| scope.wire_scope()).collect())
            .map_err(map_member_prepare_error)
    }

    pub fn as_payment(&self) -> Option<&ValidatedSpend> {
        match &self.inner {
            ValidatedSigningMember::Payment(value) => Some(value),
            ValidatedSigningMember::VotingDelegation(_) => None,
        }
    }

    pub fn as_voting_delegation(&self) -> Option<&ValidatedVotingDelegation> {
        match &self.inner {
            ValidatedSigningMember::Payment(_) => None,
            ValidatedSigningMember::VotingDelegation(value) => Some(value),
        }
    }

    pub fn into_payment(self) -> Result<ValidatedSpend, Self> {
        match self.inner {
            ValidatedSigningMember::Payment(value) => Ok(*value),
            inner @ ValidatedSigningMember::VotingDelegation(_) => Err(Self { inner }),
        }
    }

    pub fn into_voting_delegation(self) -> Result<ValidatedVotingDelegation, Self> {
        match self.inner {
            inner @ ValidatedSigningMember::Payment(_) => Err(Self { inner }),
            ValidatedSigningMember::VotingDelegation(value) => Ok(*value),
        }
    }

    /// Rechecks only immutable transaction and review data, never native authority.
    pub fn revalidate_exact(
        self,
        context: &SigningAccountContext,
    ) -> Result<Self, SigningRoundPrepareError> {
        let inner = match self.inner {
            ValidatedSigningMember::Payment(value) => value
                .revalidate_exact()
                .map(|fresh| ValidatedSigningMember::Payment(Box::new(fresh)))
                .map_err(MemberError::Spend),
            ValidatedSigningMember::VotingDelegation(value) => value
                .revalidate_exact(context)
                .map(|fresh| ValidatedSigningMember::VotingDelegation(Box::new(fresh)))
                .map_err(MemberError::Voting),
        }
        .map_err(map_member_prepare_error)?;
        Ok(Self { inner })
    }

    pub(crate) fn verify_sapling_proof_keys(
        &self,
        keys: &[vault_protocol::ScopedSaplingProofKey],
    ) -> Result<(), MemberError> {
        self.inner.verify_sapling_proof_keys(keys)
    }

    pub(crate) fn verify_response(
        &self,
        response: &vault_protocol::SigningResponse,
    ) -> Result<(), MemberError> {
        self.inner.verify_response(response)
    }
}

impl<'a> From<&'a ValidatedMember> for SigningMemberRef<'a> {
    fn from(value: &'a ValidatedMember) -> Self {
        Self::from(&value.inner)
    }
}

/// A computed candidate or retained validation prefix, never native acceptance.
pub struct ComputedPrefix {
    kind: PrefixKind,
}

enum PrefixKind {
    Candidate {
        inner: ComputedPurposePrefix,
        manifest_digest: LogicalManifestDigest,
    },
    Retained(Arc<RoundPrefixState>),
}

impl ComputedPrefix {
    fn inner(&self) -> &ComputedPurposePrefix {
        match &self.kind {
            PrefixKind::Candidate { inner, .. } => inner,
            PrefixKind::Retained(value) => &value.inner,
        }
    }

    fn retained(&self) -> Option<&Arc<RoundPrefixState>> {
        match &self.kind {
            PrefixKind::Candidate { .. } => None,
            PrefixKind::Retained(value) => Some(value),
        }
    }

    pub fn digest(&self) -> [u8; 32] {
        self.inner().digest()
    }

    pub fn canonical_cbor(&self) -> &[u8] {
        self.inner().canonical_cbor()
    }

    /// Retains computed graph data. The native owner separately accepts and publishes it.
    pub fn into_prefix(
        self,
        request: SigningRoundRequest,
        prior: Option<Arc<Self>>,
    ) -> Result<(Self, Arc<LogicalSigningManifest>), SigningRoundPrepareError> {
        let PrefixKind::Candidate {
            inner,
            manifest_digest,
        } = self.kind
        else {
            return Err(SigningRoundPrepareError::Binding);
        };
        let manifest = match prior {
            Some(prefix) => Arc::clone(
                &prefix
                    .retained()
                    .ok_or(SigningRoundPrepareError::Binding)?
                    .manifest,
            ),
            None => Arc::new(
                request
                    .into_round_zero_manifest()
                    .map_err(|_| SigningRoundPrepareError::Binding)?,
            ),
        };
        if manifest.digest() != manifest_digest {
            return Err(SigningRoundPrepareError::Binding);
        }
        Ok((
            Self {
                kind: PrefixKind::Retained(Arc::new(RoundPrefixState {
                    inner,
                    manifest: Arc::clone(&manifest),
                })),
            },
            manifest,
        ))
    }
}

/// An exact request and its immutable member/prefix review facts.
pub struct ValidatedRound {
    state: PreparedRoundState,
    prior: Option<Arc<ComputedPrefix>>,
}

type RoundParts = (
    SigningRoundRequest,
    Vec<ValidatedMember>,
    ComputedPrefix,
    Option<Arc<ComputedPrefix>>,
    SigningRoundReview,
    SigningRoundLimits,
);

impl ValidatedRound {
    pub fn review(&self) -> &SigningRoundReview {
        &self.state.review
    }

    pub fn projected_prefix_digest(&self) -> [u8; 32] {
        self.state.candidate.digest()
    }

    pub fn final_round(&self) -> bool {
        self.state.final_round()
    }

    pub fn round_count(&self) -> usize {
        self.state.round_count()
    }

    pub fn member_reviews(&self) -> impl ExactSizeIterator<Item = (u32, SigningMemberReview<'_>)> {
        self.state.member_reviews()
    }

    pub fn member_review_hashes(&self) -> impl ExactSizeIterator<Item = (u32, ReviewHash)> + '_ {
        self.state
            .members
            .iter()
            .zip(self.state.request.children())
            .map(|(member, child)| (child.global_ordinal(), *member.review_hash()))
    }

    pub fn members(&self) -> impl ExactSizeIterator<Item = (u32, &ValidatedMember)> {
        self.state
            .members
            .iter()
            .zip(self.state.request.children())
            .map(|(member, child)| (child.global_ordinal(), member))
    }

    pub fn response_projection(
        &self,
        fragment_data_bytes: usize,
    ) -> Result<SigningRoundResponseProjection, SigningRoundProjectionError> {
        self.state.response_projection(fragment_data_bytes)
    }

    pub fn into_parts(self) -> RoundParts {
        let PreparedRoundState {
            request,
            members,
            candidate,
            review,
            limits,
            prior: _,
        } = self.state;
        let manifest_digest = request.manifest_digest();
        (
            request,
            members,
            ComputedPrefix {
                kind: PrefixKind::Candidate {
                    inner: candidate,
                    manifest_digest,
                },
            },
            self.prior,
            review,
            limits,
        )
    }
}

pub fn prepare(
    context: &SigningAccountContext,
    policy: SpendPolicy,
    request: SigningRoundRequest,
    prior: Option<Arc<ComputedPrefix>>,
    limits: SigningRoundLimits,
) -> Result<ValidatedRound, SigningRoundPrepareError> {
    let inner_prior = prior
        .as_ref()
        .map(|value| {
            value
                .retained()
                .cloned()
                .ok_or(SigningRoundPrepareError::Binding)
        })
        .transpose()?;
    let state = crate::signing_round_verification::prepare_round(
        context,
        policy,
        request,
        inner_prior,
        limits,
    )?;
    Ok(ValidatedRound { state, prior })
}

pub fn recompute_candidate_review(
    request: &SigningRoundRequest,
    manifest: &LogicalSigningManifest,
    round: &LogicalManifestRound,
    prior: Option<&ComputedPrefix>,
    members: &[(u32, &ValidatedMember)],
    limits: &SigningRoundLimits,
) -> Result<(ComputedPrefix, SigningRoundReview), SigningRoundPrepareError> {
    let mut refs = Vec::new();
    refs.try_reserve_exact(members.len())
        .map_err(|_| SigningRoundPrepareError::ResourceLimit)?;
    refs.extend(
        members
            .iter()
            .map(|(ordinal, member)| (*ordinal, SigningMemberRef::from(*member))),
    );
    let (candidate, review) = crate::signing_round_verification::compute_candidate_review(
        request,
        manifest,
        round,
        prior.map(ComputedPrefix::inner),
        &refs,
        limits,
    )?;
    Ok((
        ComputedPrefix {
            kind: PrefixKind::Candidate {
                inner: candidate,
                manifest_digest: manifest.digest(),
            },
        },
        review,
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    use vault_protocol::{Message, UrMessageType};

    fn fixture() -> (
        SigningAccountContext,
        SigningRoundRequest,
        SigningRoundLimits,
    ) {
        let Message::AccountExport(export) = Message::decode_for_ur_type(
            UrMessageType::Account.as_str(),
            include_bytes!("../../../fixtures/signing-round-v1/testnet/base-ordinary-ironwood/account-export.cbor"),
        ).unwrap() else { panic!("synthetic account export") };
        let context = SigningAccountContext::from_account_export(&export).unwrap();
        let request = SigningRoundRequest::decode(include_bytes!(
            "../../../fixtures/signing-round-v1/testnet/base-ordinary-ironwood/rounds/000-request.cbor"
        )).unwrap();
        let limits =
            SigningRoundLimits::new(64, 4096, 96, 8 * 1024 * 1024, 8 * 1024 * 1024, 64).unwrap();
        (context, request, limits)
    }

    #[test]
    fn computed_prefix_rejects_an_unrelated_manifest() {
        let (context, request, limits) = fixture();
        let prepared = prepare(
            &context,
            SpendPolicy::provisional(request.network()),
            request.clone(),
            None,
            limits,
        )
        .unwrap();
        let (_, _, candidate, _, _, _) = prepared.into_parts();
        let manifest = request.manifest().unwrap();
        let unrelated = LogicalSigningManifest::new(
            vault_protocol::logical_manifest::LogicalOperationId::new([0x93; 32]),
            manifest.network(),
            manifest.account_commitment(),
            manifest.children().to_vec(),
            manifest.rounds().to_vec(),
            manifest.edges().to_vec(),
        )
        .unwrap();
        let substituted =
            SigningRoundRequest::round_zero(unrelated, request.children().to_vec()).unwrap();
        assert!(matches!(
            candidate.into_prefix(substituted, None),
            Err(SigningRoundPrepareError::Binding)
        ));

        let prepared = prepare(
            &context,
            SpendPolicy::provisional(request.network()),
            request,
            None,
            limits,
        )
        .unwrap();
        let (request, _, candidate, prior, _, _) = prepared.into_parts();
        let digest = candidate.digest();
        let (retained, _) = candidate.into_prefix(request, prior).unwrap();
        assert_eq!(retained.digest(), digest);
    }
}
