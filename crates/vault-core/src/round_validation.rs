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

    pub(crate) fn fact_count(&self) -> Option<usize> {
        self.inner.fact_count()
    }

    pub(crate) fn resource_bytes(&self) -> Option<usize> {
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
        inner: Box<ComputedPurposePrefix>,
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
                    inner: *inner,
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
                    inner: Box::new(candidate),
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
                inner: Box::new(candidate),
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

#[cfg(test)]
mod regression_tests {
    use super::*;
    use crate::governance::{GovernanceContext, PaddingOpening, RealNoteOpening, context_key};
    use vault_protocol::{
        Message, RequestId, UrMessageType,
        logical_manifest::{
            LogicalManifestChild, LogicalManifestRound, LogicalOperationId, LogicalSigningManifest,
        },
        signing_round::SigningRoundRequestChild,
    };
    mod fixtures {
        include!(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../test-support/governance/governance_fixture.rs"
        ));
    }
    mod support {
        include!(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../test-support/governance/governance.rs"
        ));
    }
    fn voting_request(f: &fixtures::Fixture) -> SigningRoundRequest {
        let account = fixtures::account(f);
        let children: Vec<_> = (0..f.pczts.len())
            .map(|index| {
                let mut id = [0x59; 32];
                id[0] = index as u8;
                SigningRoundRequestChild::new(
                    index as u32,
                    SigningRequest::new(
                        RequestId::new(id),
                        account.account_export().network,
                        account.account_export().account_commitment,
                        fixtures::decorate(f, index),
                    )
                    .unwrap(),
                )
            })
            .collect();
        let manifest = LogicalSigningManifest::new(
            LogicalOperationId::new([0x54; 32]),
            account.account_export().network,
            account.account_export().account_commitment,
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
            vec![LogicalManifestRound::new(0, 0, children.len() as u32)],
            vec![],
        )
        .unwrap();
        SigningRoundRequest::round_zero(manifest, children).unwrap()
    }

    fn limits() -> SigningRoundLimits {
        SigningRoundLimits::new(64, 4096, 96, 8 * 1024 * 1024, 8 * 1024 * 1024, 64).unwrap()
    }

    fn payment_fixture() -> (SigningAccountContext, SigningRoundRequest) {
        let Message::AccountExport(export) = Message::decode_for_ur_type(
            UrMessageType::Account.as_str(),
            include_bytes!("../../../fixtures/signing-round-v1/testnet/base-ordinary-ironwood/account-export.cbor"),
        ).unwrap() else { panic!("account export") };
        (
            SigningAccountContext::from_account_export(&export).unwrap(),
            SigningRoundRequest::decode(include_bytes!("../../../fixtures/signing-round-v1/testnet/base-ordinary-ironwood/rounds/000-request.cbor")).unwrap(),
        )
    }

    #[test]
    fn mixed_purpose_members_and_prior_prefixes_are_not_account_mismatches() {
        // Exercise the aggregation boundary with members validated by their own
        // public fixture accounts. Account/manifest binding is checked earlier.
        let (payment_context, payment_request) = payment_fixture();
        let voting_context = fixtures::account(&fixtures::FIXTURES[4]);
        let voting_request = voting_request(&fixtures::FIXTURES[4]);
        let payment = prepare(
            &payment_context,
            SpendPolicy::provisional(payment_request.network()),
            payment_request.clone(),
            None,
            limits(),
        )
        .unwrap();
        let voting = prepare(
            &voting_context,
            SpendPolicy::provisional(voting_request.network()),
            voting_request,
            None,
            limits(),
        )
        .unwrap();
        let (_, payment_members, payment_prefix, _, _, _) = payment.into_parts();
        let (_, voting_members, voting_prefix, _, _, _) = voting.into_parts();
        let manifest = payment_request.manifest().unwrap();
        let round = &manifest.rounds()[0];
        let payment_member = &payment_members[0];
        let voting_member = &voting_members[0];
        let mut errors = Vec::new();
        for (members, prior) in [
            (vec![(0, payment_member), (1, voting_member)], None),
            (vec![(0, voting_member), (1, payment_member)], None),
            (vec![(0, payment_member)], Some(&voting_prefix)),
            (vec![(0, voting_member)], Some(&payment_prefix)),
        ] {
            let error = recompute_candidate_review(
                &payment_request,
                manifest,
                round,
                prior,
                &members,
                &limits(),
            )
            .err()
            .unwrap();
            errors.push(error);
        }
        assert!(matches!(
            recompute_candidate_review(&payment_request, manifest, round, None, &[], &limits()),
            Err(SigningRoundPrepareError::Binding)
        ));
        assert!(matches!(
            prepare(
                &voting_context,
                SpendPolicy::provisional(payment_request.network()),
                payment_request,
                None,
                limits()
            ),
            Err(SigningRoundPrepareError::Binding)
        ));
        assert_eq!(
            errors,
            vec![
                SigningRoundPrepareError::MixedPurpose,
                SigningRoundPrepareError::MixedPurpose,
                SigningRoundPrepareError::MixedPurpose,
                SigningRoundPrepareError::MixedPurpose
            ]
        );
    }

    #[test]
    fn payment_self_move_then_external_payment_remains_one_purpose() {
        use crate::signing_round_verification::{prepare_round_continuation, prepare_round_zero};
        let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fixtures/signing-round-v1/testnet/base-owned-transparent-two-round");
        let Message::AccountExport(export) = Message::decode_for_ur_type(
            UrMessageType::Account.as_str(),
            &std::fs::read(root.join("account-export.cbor")).unwrap(),
        )
        .unwrap() else {
            panic!("account export")
        };
        let context = SigningAccountContext::from_account_export(&export).unwrap();
        let request = SigningRoundRequest::decode(
            &std::fs::read(root.join("rounds/000-request.cbor")).unwrap(),
        )
        .unwrap();
        let policy = SpendPolicy::provisional(request.network());
        let first = prepare_round_zero(&context, policy, request, limits()).unwrap();
        assert_eq!(first.review().purpose(), SigningPurpose::Payment);
        assert!(
            first
                .review()
                .pools()
                .iter()
                .any(|pool| pool.owned_output_zat() > 0)
        );
        assert!(
            first
                .review()
                .pools()
                .iter()
                .all(|pool| pool.external_output_zat() == 0)
        );
        let prefix = Arc::new(
            first
                .verify_response(&std::fs::read(root.join("rounds/000-response.cbor")).unwrap())
                .unwrap()
                .into_parts()
                .1,
        );
        let next = SigningRoundRequest::decode(
            &std::fs::read(root.join("rounds/001-request.cbor")).unwrap(),
        )
        .unwrap();
        let second = prepare_round_continuation(&context, policy, next, prefix, limits()).unwrap();
        assert_eq!(second.review().purpose(), SigningPurpose::Payment);
        assert!(
            second
                .review()
                .pools()
                .iter()
                .any(|pool| pool.external_output_zat() > 0)
        );
    }

    #[test]
    fn every_voting_member_rejects_a_changed_review_before_native_signing() {
        for fixture in &fixtures::FIXTURES {
            assert_eq!(fixture.signatures.len(), fixture.pczts.len());
            let context = fixtures::account(fixture);
            let request = voting_request(fixture);
            for changed in 0..request.children().len() {
                let mut prepared = prepare(
                    &context,
                    SpendPolicy::provisional(request.network()),
                    request.clone(),
                    None,
                    limits(),
                )
                .unwrap();
                prepared.state.members[changed]
                    .inner
                    .invalidate_review_hash_for_test();
                let (_, members, _, _, _, _) = prepared.into_parts();
                for (index, member) in members.into_iter().enumerate() {
                    let result = member.revalidate_exact(&context);
                    assert_eq!(result.is_err(), index == changed);
                }
            }
        }
    }

    #[test]
    fn payment_member_and_facades_preserve_exact_private_review_data() {
        let Message::AccountExport(export)=Message::decode_for_ur_type(UrMessageType::Account.as_str(),include_bytes!("../../../fixtures/signing-round-v1/testnet/base-ordinary-ironwood/account-export.cbor")).unwrap() else { panic!("account export") };
        let context = SigningAccountContext::from_account_export(&export).unwrap();
        let request=SigningRoundRequest::decode(include_bytes!("../../../fixtures/signing-round-v1/testnet/base-ordinary-ironwood/rounds/000-request.cbor")).unwrap();
        let policy = SpendPolicy::provisional(request.network());
        let native = prepare(&context, policy, request.clone(), None, limits()).unwrap();
        let pure = crate::signing_round_verification::prepare_round_zero(
            &context,
            policy,
            request.clone(),
            limits(),
        )
        .unwrap();
        assert_eq!(
            native.state.candidate.canonical_cbor(),
            pure.state.candidate.canonical_cbor()
        );
        assert_eq!(
            native.state.members[0].required_signatures(),
            pure.state.members[0].required_signatures()
        );
        let mut changed = prepare(&context, policy, request, None, limits()).unwrap();
        changed.state.members[0]
            .inner
            .invalidate_review_hash_for_test();
        let (_, mut members, _, _, _, _) = changed.into_parts();
        assert!(members.remove(0).revalidate_exact(&context).is_err());
    }

    #[test]
    fn candidate_recomputation_rechecks_an_unproven_future_parent() {
        let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(
            "../../fixtures/transparent-tex-operations/linked-ordinary-shielded-parent-testnet",
        );
        let descriptor: serde_json::Value =
            serde_json::from_slice(&std::fs::read(root.join("manifest.json")).unwrap()).unwrap();
        let file = descriptor["files"]["request.cbor"]["path"]
            .as_str()
            .unwrap_or("request.cbor");
        let Message::SigningRoundRequest(linked) = Message::decode_for_ur_type(
            UrMessageType::RoundRequest.as_str(),
            &std::fs::read(root.join(file)).unwrap(),
        )
        .unwrap() else {
            panic!("round request")
        };
        let original = linked.manifest().unwrap();
        let edge = &original.edges()[0];
        let manifest = LogicalSigningManifest::new(
            original.operation_id(),
            original.network(),
            original.account_commitment(),
            original.children().to_vec(),
            vec![
                LogicalManifestRound::new(0, 0, 1),
                LogicalManifestRound::new(1, 1, 2),
            ],
            vec![vault_protocol::logical_manifest::LogicalManifestEdge::new(
                0,
                vault_protocol::PoolId::Transparent,
                edge.parent_output_index(),
                1,
                vault_protocol::PoolId::Transparent,
                edge.child_input_index(),
            )],
        )
        .unwrap();
        let request =
            SigningRoundRequest::round_zero(manifest, vec![linked.children()[0].clone()]).unwrap();
        let export = crate::public_test_contexts::export(request.network(), "native-payment");
        let context = SigningAccountContext::from_account_export(&export).unwrap();
        crate::signing_round_verification::skip_next_prepare_future_parent_guard_for_test();
        let prepared = prepare(
            &context,
            SpendPolicy::provisional(request.network()),
            request,
            None,
            limits(),
        )
        .unwrap();
        let (request, members, _, prior, _, limits) = prepared.into_parts();
        let fresh: Vec<_> = members
            .into_iter()
            .map(|member| member.revalidate_exact(&context).unwrap())
            .collect();
        let refs: Vec<_> = fresh
            .iter()
            .enumerate()
            .map(|(i, m)| (i as u32, m))
            .collect();
        let manifest = request.manifest().unwrap();
        assert!(matches!(
            recompute_candidate_review(
                &request,
                manifest,
                &manifest.rounds()[0],
                prior.as_deref(),
                &refs,
                &limits
            ),
            Err(SigningRoundPrepareError::FutureTransparentDependencyUnproven)
        ));
    }
}
