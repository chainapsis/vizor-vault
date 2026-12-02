//! Privileged operation ownership for direct native custody adapters.
//!
//! This module does not authenticate the user. The mobile owner checks its
//! original deadline and native lifecycle, and a trusted platform adapter must
//! obtain the borrowed bytes through the approved protected key-access operation.
//! Neither this surface nor its lease is exposed through the Dart JSON bridge.

#[cfg(feature = "native-vault")]
use std::{collections::BTreeSet, sync::Arc};

use vault_protocol::ReviewHash;
#[cfg(feature = "native-vault")]
use vault_protocol::signing_round::{
    AcceptedPrefixDigest, SigningRoundRequest, SigningRoundResponse, SigningRoundResponseItem,
};
use zeroize::Zeroize;
#[cfg(feature = "native-vault")]
use zeroize::Zeroizing;

#[cfg(feature = "native-vault")]
use crate::{
    native_vault::FreshVaultSigningContext, native_vault::VaultProcessViewingIdentity,
    native_vault::VaultViewingIdentityBinding, signing_member::MemberError,
};
use vault_core::spend::SpendPolicy;

struct NativeLease([u8; 32]);

impl Drop for NativeLease {
    fn drop(&mut self) {
        self.0.zeroize();
    }
}

use vault_core::{
    round_validation::{
        ComputedPrefix, ValidatedRound, prepare as prepare_round,
        recompute_candidate_review as compute_candidate_review,
    },
    signing_round_verification::{SigningMemberReview, SigningRoundLimits},
};
#[cfg(feature = "native-vault")]
use vault_core::{
    signing_round_verification::SigningRoundLimitError,
    signing_round_verification::SigningRoundMemberChangeIndexReview,
    signing_round_verification::SigningRoundPoolReview,
    signing_round_verification::SigningRoundPrepareError,
    signing_round_verification::SigningRoundProjectionError,
    signing_round_verification::SigningRoundResponseProjection,
    signing_round_verification::SigningRoundReview,
    signing_round_verification::SigningRoundReviewBinding,
    signing_round_verification::SigningRoundVerifiedIntermediate,
};
#[cfg(all(test, feature = "native-vault"))]
use vault_core::{
    signing_round_verification::map_member_prepare_error,
    signing_round_verification::map_prefix_prepare_error,
    signing_round_verification::member_resource_bytes,
    signing_round_verification::reject_unproven_future_transparent_parents,
    signing_round_verification::skip_next_prepare_future_parent_guard_for_test,
};
use vault_protocol::logical_manifest::LogicalSigningManifest;

#[cfg(feature = "native-vault")]
#[derive(Debug, PartialEq, Eq)]
pub enum SigningRoundApprovalError {
    BindingMismatch,
    EntropyUnavailable,
}

#[cfg(feature = "native-vault")]
#[derive(Debug, PartialEq, Eq)]
pub enum SigningRoundFinishError {
    LeaseMismatch,
    IdentityMismatch,
    Revalidation,
    BindingMismatch,
    Signing,
    Protocol,
    ResourceLimit,
}

#[cfg(feature = "native-vault")]
pub struct ComputedSigningPrefix {
    state: Arc<ComputedPrefix>,
    manifest: Arc<LogicalSigningManifest>,
}

#[cfg(feature = "native-vault")]
impl ComputedSigningPrefix {
    pub fn digest(&self) -> [u8; 32] {
        self.state.digest()
    }
    #[cfg(test)]
    pub(crate) fn accepted_round_index(&self) -> u32 {
        self.state.inner.accepted_round_index()
    }
    #[cfg(test)]
    pub(crate) fn next_ordinal(&self) -> u32 {
        self.state.inner.next_ordinal()
    }
}

#[cfg(feature = "native-vault")]
pub struct PreparedSigningRound {
    state: ValidatedRound,
    limits: SigningRoundLimits,
    identity: VaultViewingIdentityBinding,
    prior: Option<Arc<ComputedSigningPrefix>>,
}

#[cfg(feature = "native-vault")]
impl PreparedSigningRound {
    pub fn review(&self) -> &SigningRoundReview {
        self.state.review()
    }
    pub fn projected_prefix_digest(&self) -> [u8; 32] {
        self.state.projected_prefix_digest()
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
    pub fn member_reviews_with_hashes(
        &self,
    ) -> impl ExactSizeIterator<Item = (u32, SigningMemberReview<'_>, ReviewHash)> + '_ {
        self.state
            .member_reviews()
            .zip(self.state.member_review_hashes())
            .map(|((ordinal, review), (_, hash))| (ordinal, review, hash))
    }
    pub fn response_projection(
        &self,
        fragment_data_bytes: usize,
    ) -> Result<SigningRoundResponseProjection, SigningRoundProjectionError> {
        self.state.response_projection(fragment_data_bytes)
    }

    /// Encodes exact validator-produced current-member reviews for the native
    /// review owner. The custody-free facade exposes only structured borrows.
    pub fn encode_member_review_payload(
        &self,
    ) -> Result<Zeroizing<Vec<u8>>, SigningRoundProjectionError> {
        let mut encoded = Zeroizing::new(Vec::new());
        encoded
            .try_reserve_exact(9)
            .map_err(|_| SigningRoundProjectionError::ResourceLimit)?;
        encoded.extend_from_slice(b"SRVW\x02");
        encoded.extend_from_slice(
            &u32::try_from(self.state.members().len())
                .map_err(|_| SigningRoundProjectionError::ResourceLimit)?
                .to_be_bytes(),
        );
        for (ordinal, member) in self.state.members() {
            let review = Zeroizing::new(
                member
                    .canonical_review_bytes()
                    .map_err(|_| SigningRoundProjectionError::Protocol)?,
            );
            let next = encoded
                .len()
                .checked_add(9)
                .and_then(|value| value.checked_add(review.len()))
                .ok_or(SigningRoundProjectionError::ResourceLimit)?;
            if next > self.limits.max_review_bytes {
                return Err(SigningRoundProjectionError::ResourceLimit);
            }
            encoded
                .try_reserve_exact(
                    9usize
                        .checked_add(review.len())
                        .ok_or(SigningRoundProjectionError::ResourceLimit)?,
                )
                .map_err(|_| SigningRoundProjectionError::ResourceLimit)?;
            encoded.extend_from_slice(&ordinal.to_be_bytes());
            encoded.push(match member.purpose() {
                vault_core::signing_round_verification::SigningPurpose::Payment => 0,
                vault_core::signing_round_verification::SigningPurpose::VotingDelegation => 1,
            });
            encoded.extend_from_slice(
                &u32::try_from(review.len())
                    .map_err(|_| SigningRoundProjectionError::ResourceLimit)?
                    .to_be_bytes(),
            );
            encoded.extend_from_slice(&review);
        }
        Ok(encoded)
    }

    pub fn approve(
        self,
        observed: SigningRoundReviewBinding,
    ) -> Result<NativeSigningRoundOperation, SigningRoundApprovalError> {
        if observed != self.state.review().binding() {
            return Err(SigningRoundApprovalError::BindingMismatch);
        }
        let mut lease = NativeLease([0; 32]);
        for _ in 0..3 {
            getrandom::fill(&mut lease.0)
                .map_err(|_| SigningRoundApprovalError::EntropyUnavailable)?;
            if lease.0 != [0; 32] {
                return Ok(NativeSigningRoundOperation {
                    prepared: self,
                    lease,
                });
            }
        }
        Err(SigningRoundApprovalError::EntropyUnavailable)
    }
}

#[cfg(feature = "native-vault")]
/// One approved native signing round. Completion remains behind
/// [`crate::native_vault::VaultMaterial`], which supplies freshly retrieved
/// selected material.
///
/// ```compile_fail
/// fn cannot_finish_with_host_seed(
///     operation: vault_store::native_operation::NativeSigningRoundOperation,
///     lease: &[u8; 32],
///     identity: &vault_store::native_vault::VaultProcessViewingIdentity,
///     seed: &[u8],
/// ) {
///     let _ = operation.finish(lease, identity, seed);
/// }
/// ```
pub struct NativeSigningRoundOperation {
    prepared: PreparedSigningRound,
    lease: NativeLease,
}

#[cfg(feature = "native-vault")]
impl NativeSigningRoundOperation {
    pub fn lease_bytes(&self) -> &[u8; 32] {
        &self.lease.0
    }

    pub fn into_prepared(self) -> PreparedSigningRound {
        self.prepared
    }

    pub(crate) fn matches_lease(&self, candidate: &[u8; 32]) -> bool {
        self.lease.0 == *candidate
    }

    pub(crate) fn finish_with_context(
        self,
        candidate_lease: &[u8; 32],
        mut context: FreshVaultSigningContext,
    ) -> Result<CompletedSigningRound, SigningRoundFinishError> {
        if self.lease.0 != *candidate_lease {
            return Err(SigningRoundFinishError::LeaseMismatch);
        }
        let PreparedSigningRound {
            state,
            identity,
            prior: native_prior,
            limits: _,
        } = self.prepared;
        let (request, members, prepared_candidate, prior, prepared_review, limits) =
            state.into_parts();
        if identity != context.identity().binding() {
            return Err(SigningRoundFinishError::IdentityMismatch);
        }
        match (&native_prior, &prior) {
            (None, None) => {}
            (Some(native), Some(shared)) if Arc::ptr_eq(&native.state, shared) => {}
            _ => return Err(SigningRoundFinishError::BindingMismatch),
        }
        let mut fresh = Vec::new();
        fresh
            .try_reserve_exact(members.len())
            .map_err(|_| SigningRoundFinishError::ResourceLimit)?;
        for member in members {
            fresh.push(
                crate::signing_member::revalidate(
                    member,
                    context.identity().signing_account(),
                    &context,
                )
                .map_err(|error| {
                    map_member_finish_error(error, SigningRoundFinishError::Revalidation)
                })?,
            );
        }
        #[cfg(test)]
        if SIGNING_ROUND_FINISH_RESOURCE_FAULT.with(|fault| fault.replace(false)) {
            return Err(SigningRoundFinishError::ResourceLimit);
        }
        let mut refs = Vec::new();
        refs.try_reserve_exact(fresh.len())
            .map_err(|_| SigningRoundFinishError::ResourceLimit)?;
        for (child, member) in request.children().iter().zip(&fresh) {
            refs.push((child.global_ordinal(), member.as_ref()));
        }
        let (candidate, review) = {
            let manifest = match &native_prior {
                Some(prefix) => prefix.manifest.as_ref(),
                None => request
                    .manifest()
                    .ok_or(SigningRoundFinishError::BindingMismatch)?,
            };
            let round = manifest
                .rounds()
                .get(
                    usize::try_from(request.round_index())
                        .map_err(|_| SigningRoundFinishError::BindingMismatch)?,
                )
                .ok_or(SigningRoundFinishError::BindingMismatch)?;
            let (candidate, review) = compute_candidate_review(
                &request,
                manifest,
                round,
                prior.as_deref(),
                &refs,
                &limits,
            )
            .map_err(map_aggregate_finish_error)?;
            (candidate, review)
        };
        if candidate.canonical_cbor() != prepared_candidate.canonical_cbor()
            || review.binding() != prepared_review.binding()
        {
            return Err(SigningRoundFinishError::BindingMismatch);
        }
        let mut expected = Vec::new();
        expected
            .try_reserve_exact(fresh.len())
            .map_err(|_| SigningRoundFinishError::ResourceLimit)?;
        for (child, member) in request.children().iter().zip(&fresh) {
            let mut coordinates = Vec::new();
            coordinates
                .try_reserve_exact(member.as_ref().required_signatures().len())
                .map_err(|_| SigningRoundFinishError::ResourceLimit)?;
            for location in member.as_ref().required_signatures() {
                coordinates.push((
                    pool_from_review(location.pool)
                        .map_err(|_| SigningRoundFinishError::BindingMismatch)?,
                    location.action_index,
                ));
            }
            expected.push((child.global_ordinal(), coordinates));
        }
        let mut transparent_children = BTreeSet::new();
        let mut sapling_scopes = BTreeSet::new();
        for member in &fresh {
            member.collect_transparent_children(&mut transparent_children);
            member
                .collect_sapling_scopes(&mut sapling_scopes)
                .map_err(|error| {
                    map_member_finish_error(error, SigningRoundFinishError::Revalidation)
                })?;
        }
        let signing_keys = context
            .prepare_signing_keys(transparent_children, sapling_scopes)
            .map_err(|_| SigningRoundFinishError::Revalidation)?;
        let mut items = Vec::new();
        items
            .try_reserve_exact(fresh.len())
            .map_err(|_| SigningRoundFinishError::ResourceLimit)?;
        for ((_ordinal, expected), member) in expected.into_iter().zip(fresh) {
            let signed = member.sign(&signing_keys).map_err(|error| {
                map_member_finish_error(error, SigningRoundFinishError::Signing)
            })?;
            items.push(SigningRoundResponseItem::new(signed.signatures));
            let actual = items
                .last()
                .expect("just pushed response item")
                .signatures();
            if actual.len() != expected.len()
                || actual
                    .iter()
                    .zip(&expected)
                    .any(|(actual, expected)| (actual.pool, actual.action_index) != *expected)
            {
                return Err(SigningRoundFinishError::BindingMismatch);
            }
        }
        let sapling_proof_keys = signing_keys
            .into_sapling_proof_keys(context.identity().signing_account().account_context())
            .map_err(|_| SigningRoundFinishError::Revalidation)?;
        let typed_response = SigningRoundResponse::new_with_sapling_proof_keys(
            &request,
            ReviewHash::new(*review.binding().as_bytes()),
            AcceptedPrefixDigest::new(candidate.digest()),
            items,
            sapling_proof_keys,
        )
        .map_err(|_| SigningRoundFinishError::Protocol)?;
        let canonical_response = typed_response
            .encode_sensitive()
            .map_err(|_| SigningRoundFinishError::Protocol)?;
        let (candidate, manifest) = candidate
            .into_prefix(request, prior)
            .map_err(|_| SigningRoundFinishError::BindingMismatch)?;
        Ok(CompletedSigningRound {
            typed_response,
            canonical_response,
            candidate: ComputedSigningPrefix {
                state: Arc::new(candidate),
                manifest,
            },
        })
    }
}

#[cfg(all(test, feature = "native-vault"))]
thread_local! {
    static SIGNING_ROUND_FINISH_RESOURCE_FAULT: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

#[cfg(all(test, feature = "native-vault"))]
fn fail_next_signing_round_finish_with_resource_limit() {
    SIGNING_ROUND_FINISH_RESOURCE_FAULT.with(|fault| fault.set(true));
}

#[cfg(feature = "native-vault")]
/// A completed response and an unaccepted computed prefix candidate. This type
/// exposes no continuation or publication authority.
///
/// ```compile_fail
/// fn cannot_accept_candidate(
///     completed: vault_store::native_operation::CompletedSigningRound,
/// ) {
///     completed.candidate().accept();
/// }
/// ```
pub struct CompletedSigningRound {
    typed_response: SigningRoundResponse,
    canonical_response: Zeroizing<Vec<u8>>,
    candidate: ComputedSigningPrefix,
}

#[cfg(feature = "native-vault")]
pub struct CompletedSigningRoundResponse {
    typed_response: SigningRoundResponse,
    canonical_response: Zeroizing<Vec<u8>>,
}

#[cfg(feature = "native-vault")]
impl CompletedSigningRoundResponse {
    pub fn response(&self) -> &SigningRoundResponse {
        &self.typed_response
    }

    pub fn canonical_response(&self) -> &[u8] {
        &self.canonical_response
    }
}

#[cfg(feature = "native-vault")]
impl CompletedSigningRound {
    pub fn response(&self) -> &SigningRoundResponse {
        &self.typed_response
    }
    pub fn canonical_response(&self) -> &[u8] {
        &self.canonical_response
    }
    pub fn candidate(&self) -> &ComputedSigningPrefix {
        &self.candidate
    }

    /// Splits a completed result into response ownership and an unaccepted
    /// prefix candidate. Neither part grants continuation authority.
    pub fn into_publication_parts(self) -> (CompletedSigningRoundResponse, ComputedSigningPrefix) {
        (
            CompletedSigningRoundResponse {
                typed_response: self.typed_response,
                canonical_response: self.canonical_response,
            },
            self.candidate,
        )
    }

    #[cfg(feature = "test-authorization")]
    pub fn replace_response_for_test(
        mut self,
        typed_response: SigningRoundResponse,
    ) -> Result<Self, vault_protocol::Error> {
        self.canonical_response = typed_response.encode_sensitive()?;
        self.typed_response = typed_response;
        Ok(self)
    }
}

#[cfg(feature = "native-vault")]
pub(crate) fn prepare_signing_round_zero(
    identity: &VaultProcessViewingIdentity,
    policy: SpendPolicy,
    request: SigningRoundRequest,
    limits: SigningRoundLimits,
) -> Result<PreparedSigningRound, SigningRoundPrepareError> {
    let state = prepare_round(identity.signing_account(), policy, request, None, limits)?;
    Ok(PreparedSigningRound {
        state,
        limits,
        identity: identity.binding(),
        prior: None,
    })
}

#[cfg(feature = "native-vault")]
pub(crate) fn prepare_signing_round_continuation(
    identity: &VaultProcessViewingIdentity,
    policy: SpendPolicy,
    request: SigningRoundRequest,
    prior: Arc<ComputedSigningPrefix>,
    limits: SigningRoundLimits,
) -> Result<PreparedSigningRound, SigningRoundPrepareError> {
    let state = prepare_round(
        identity.signing_account(),
        policy,
        request,
        Some(Arc::clone(&prior.state)),
        limits,
    )?;
    Ok(PreparedSigningRound {
        state,
        limits,
        identity: identity.binding(),
        prior: Some(prior),
    })
}

fn pool_from_review(
    pool: vault_core::spend::ReviewPool,
) -> Result<vault_protocol::PoolId, SigningRoundPrepareError> {
    match pool {
        vault_core::spend::ReviewPool::Transparent => Ok(vault_protocol::PoolId::Transparent),
        vault_core::spend::ReviewPool::Orchard => Ok(vault_protocol::PoolId::Orchard),
        vault_core::spend::ReviewPool::Ironwood => Ok(vault_protocol::PoolId::Ironwood),
        vault_core::spend::ReviewPool::Sapling => Ok(vault_protocol::PoolId::Sapling),
    }
}

#[cfg(feature = "native-vault")]
fn map_member_finish_error(
    error: MemberError,
    fallback: SigningRoundFinishError,
) -> SigningRoundFinishError {
    if error.is_resource() {
        SigningRoundFinishError::ResourceLimit
    } else {
        fallback
    }
}

#[cfg(feature = "native-vault")]
fn map_aggregate_finish_error(error: SigningRoundPrepareError) -> SigningRoundFinishError {
    match error {
        SigningRoundPrepareError::ResourceLimit | SigningRoundPrepareError::Arithmetic => {
            SigningRoundFinishError::ResourceLimit
        }
        _ => SigningRoundFinishError::BindingMismatch,
    }
}

#[cfg(test)]
#[path = "native_operation/round_fixture_tests.rs"]
mod round_fixture_tests;

#[cfg(test)]
#[path = "native_operation/round_voting_tests.rs"]
mod round_voting_tests;

#[cfg(test)]
mod tests {
    use super::*;
    use crate::native_vault::process_viewing_identity_from_raw_seed_for_test;
    use vault_core::verified_graph::tests::load_fixture;
    use vault_core::{spend::SpendError, spend::SpendPolicy};
    use vault_core::{verified_graph::GraphCheckError, verified_graph::prefix::PrefixError};
    use vault_protocol::{
        NetworkId, RequestId,
        logical_manifest::{LogicalManifestRound, LogicalOperationId, LogicalSigningManifest},
        signing_round::{AcceptedPrefixDigest, SigningRoundRequest, SigningRoundRequestChild},
    };

    fn round_limits() -> SigningRoundLimits {
        SigningRoundLimits::new(64, 4096, 64, 8 * 1024 * 1024, 8 * 1024 * 1024, 64).unwrap()
    }

    fn fixture_round(
        name: &str,
        nodes: usize,
        edges: usize,
    ) -> (
        crate::verified_graph::tests::LoadedFixture,
        SigningRoundRequest,
    ) {
        let fixture = load_fixture(name, nodes, edges);
        let children = fixture
            .requests
            .iter()
            .enumerate()
            .map(|(ordinal, request)| {
                SigningRoundRequestChild::new(ordinal as u32, request.clone())
            })
            .collect::<Vec<_>>();
        let manifest = LogicalSigningManifest::new(
            fixture.manifest.operation_id(),
            fixture.manifest.network(),
            fixture.manifest.account_commitment(),
            fixture.manifest.children().to_vec(),
            vec![LogicalManifestRound::new(0, 0, nodes as u32)],
            fixture.manifest.edges().to_vec(),
        )
        .unwrap();
        let request = SigningRoundRequest::round_zero(manifest, children).unwrap();
        (fixture, request)
    }

    fn fixture_partitioned_rounds(
        name: &str,
        nodes: usize,
        edges: usize,
        partitions: &[(u32, u32)],
    ) -> (
        crate::verified_graph::tests::LoadedFixture,
        LogicalSigningManifest,
    ) {
        let fixture = load_fixture(name, nodes, edges);
        let manifest = LogicalSigningManifest::new(
            fixture.manifest.operation_id(),
            fixture.manifest.network(),
            fixture.manifest.account_commitment(),
            fixture.manifest.children().to_vec(),
            partitions
                .iter()
                .enumerate()
                .map(|(index, (start, end))| LogicalManifestRound::new(index as u32, *start, *end))
                .collect(),
            fixture.manifest.edges().to_vec(),
        )
        .unwrap();
        (fixture, manifest)
    }

    fn request_for_round(
        fixture: &crate::verified_graph::tests::LoadedFixture,
        manifest: &LogicalSigningManifest,
        round_index: usize,
        prior: Option<&ComputedSigningPrefix>,
    ) -> SigningRoundRequest {
        let round = &manifest.rounds()[round_index];
        let children = (round.start_ordinal()..round.end_ordinal_exclusive())
            .map(|ordinal| {
                SigningRoundRequestChild::new(ordinal, fixture.requests[ordinal as usize].clone())
            })
            .collect();
        if round_index == 0 {
            SigningRoundRequest::round_zero(manifest.clone(), children).unwrap()
        } else {
            SigningRoundRequest::later(
                manifest.operation_id(),
                manifest.network(),
                manifest.account_commitment(),
                manifest.digest(),
                round_index as u32,
                AcceptedPrefixDigest::new(prior.unwrap().digest()),
                children,
            )
            .unwrap()
        }
    }

    fn prepared_prefix_for_graph_test(prepared: PreparedSigningRound) -> ComputedSigningPrefix {
        let PreparedSigningRound { state, prior, .. } = prepared;
        let manifest = prior.map_or_else(
            || {
                Arc::new(
                    state
                        .request
                        .manifest()
                        .expect("round zero manifest")
                        .clone(),
                )
            },
            |prior| Arc::clone(&prior.state.manifest),
        );
        ComputedSigningPrefix {
            state: Arc::new(RoundPrefixState {
                inner: state.candidate,
                manifest,
            }),
        }
    }

    fn assert_shared_prepared_equivalent(
        native: &PreparedSigningRound,
        pure: &crate::signing_round_verification::PreparedCustodyFreeRound,
    ) {
        assert_eq!(native.review(), pure.review());
        assert_eq!(
            native.state.candidate.canonical_cbor(),
            pure.state.candidate.canonical_cbor()
        );
        assert_eq!(
            native.response_projection(400).unwrap(),
            pure.response_projection(400).unwrap()
        );
        assert_eq!(native.final_round(), pure.final_round());
        let native_members = native
            .state
            .members
            .iter()
            .map(|member| (member.review(), member.required_signatures().to_vec()))
            .collect::<Vec<_>>();
        let pure_members = pure
            .state
            .members
            .iter()
            .map(|member| (member.review(), member.required_signatures().to_vec()))
            .collect::<Vec<_>>();
        assert_eq!(native_members, pure_members);
    }

    #[test]
    fn shared_verifier_matches_native_round_zero() {
        let (_fixture, request) = fixture_round("direct-canonical", 1, 0);
        let identity =
            process_viewing_identity_from_raw_seed_for_test(NetworkId::Testnet, &[0; 32]).unwrap();
        let policy = SpendPolicy::provisional(NetworkId::Testnet);
        let native = identity
            .prepare_signing_round_zero(policy, request.clone(), round_limits())
            .unwrap();
        let pure = crate::signing_round_verification::prepare_round_zero(
            identity.signing_account(),
            policy,
            request,
            round_limits(),
        )
        .unwrap();
        assert_shared_prepared_equivalent(&native, &pure);
    }

    #[test]
    fn shared_verifier_matches_native_continuation() {
        let partitions = [(0, 1), (1, 3)];
        let (fixture, manifest) = fixture_partitioned_rounds("consolidation", 3, 2, &partitions);
        let identity =
            process_viewing_identity_from_raw_seed_for_test(NetworkId::Testnet, &[0; 32]).unwrap();
        let policy = SpendPolicy::provisional(NetworkId::Testnet);
        let first_request = request_for_round(&fixture, &manifest, 0, None);
        let native_prepared = identity
            .prepare_signing_round_zero(policy, first_request.clone(), round_limits())
            .unwrap();
        let pure_prepared = crate::signing_round_verification::prepare_round_zero(
            identity.signing_account(),
            policy,
            first_request,
            round_limits(),
        )
        .unwrap();
        assert_shared_prepared_equivalent(&native_prepared, &pure_prepared);

        let native_prefix = Arc::new(prepared_prefix_for_graph_test(native_prepared));
        let pure_prefix = Arc::new(
            crate::signing_round_verification::CustodyFreeVerifiedPrefix {
                state: Arc::clone(&native_prefix.state),
            },
        );
        let second = request_for_round(&fixture, &manifest, 1, Some(&native_prefix));
        let native = identity
            .prepare_signing_round_continuation(
                policy,
                second.clone(),
                Arc::clone(&native_prefix),
                round_limits(),
            )
            .unwrap();
        let pure = crate::signing_round_verification::prepare_round_continuation(
            identity.signing_account(),
            policy,
            second,
            pure_prefix,
            round_limits(),
        )
        .unwrap();
        assert_shared_prepared_equivalent(&native, &pure);
    }

    #[test]
    fn signing_round_zero_prepares_reviews_for_raw_sdk_fixture() {
        let (_fixture, request) = fixture_round("direct-canonical", 1, 0);
        let identity =
            process_viewing_identity_from_raw_seed_for_test(NetworkId::Testnet, &[0; 32]).unwrap();
        let prepared = identity
            .prepare_signing_round_zero(
                SpendPolicy::provisional(NetworkId::Testnet),
                request,
                round_limits(),
            )
            .unwrap();
        assert_eq!(
            prepared
                .member_reviews()
                .map(|(ordinal, review)| (ordinal, review.payment().expect("payment fixture")))
                .len(),
            1
        );
        assert_eq!(prepared.review().pools().len(), 3);
        assert_ne!(prepared.projected_prefix_digest(), [0; 32]);
    }

    #[test]
    fn signing_round_preserves_resource_classification() {
        let resource_errors = [
            SpendError::ResourceBytes("bounded test".to_owned()),
            SpendError::ResourceCollections,
            SpendError::ResourceActions,
            SpendError::ResourceSignatures,
            SpendError::ResourceReviewItems,
            SpendError::ResourceReviewBytes,
            SpendError::ResourceAddress,
        ];
        for error in resource_errors {
            assert_eq!(
                map_member_prepare_error(MemberError::Spend(error)),
                SigningRoundPrepareError::ResourceLimit
            );
        }
        for error in [SpendError::ResourceReviewBytes, SpendError::ResourceAddress] {
            assert_eq!(
                map_member_finish_error(
                    MemberError::Spend(error),
                    SigningRoundFinishError::Revalidation,
                ),
                SigningRoundFinishError::ResourceLimit
            );
        }
        assert_eq!(
            map_aggregate_finish_error(map_prefix_prepare_error(PrefixError::EncodingBound)),
            SigningRoundFinishError::ResourceLimit
        );
        assert_eq!(
            map_aggregate_finish_error(map_prefix_prepare_error(PrefixError::GrowthOverflow)),
            SigningRoundFinishError::ResourceLimit
        );
        assert_eq!(
            map_prefix_prepare_error(PrefixError::Graph(GraphCheckError::GrowthOverflow)),
            SigningRoundPrepareError::ResourceLimit
        );
        assert_eq!(
            map_aggregate_finish_error(map_prefix_prepare_error(PrefixError::Graph(
                GraphCheckError::GrowthOverflow
            ))),
            SigningRoundFinishError::ResourceLimit
        );
        assert_eq!(
            map_aggregate_finish_error(SigningRoundPrepareError::Arithmetic),
            SigningRoundFinishError::ResourceLimit
        );
        assert_eq!(
            map_member_finish_error(
                MemberError::Spend(SpendError::SeedMismatch),
                SigningRoundFinishError::Revalidation,
            ),
            SigningRoundFinishError::Revalidation
        );
    }

    #[test]
    fn signing_round_continuation_retains_cumulative_graph_and_current_review_only() {
        // These graph fixtures use the published SDK raw `[0; 32]` seed. They
        // are deliberately separate from the BIP39 entropy-zero VaultMaterial
        // wrapper cases in round_fixture_tests.rs.
        let partitions = [
            (0, 2),
            (2, 4),
            (4, 12),
            (12, 24),
            (24, 36),
            (36, 48),
            (48, 60),
            (60, 61),
        ];
        let (fixture, manifest) = fixture_partitioned_rounds("multi-stage", 61, 60, &partitions);
        let identity =
            process_viewing_identity_from_raw_seed_for_test(NetworkId::Testnet, &[0; 32]).unwrap();
        let policy = SpendPolicy::provisional(NetworkId::Testnet);
        let mut accepted: Option<Arc<ComputedSigningPrefix>> = None;
        let mut previous_digest = None;
        let mut saw_prior_parent = false;

        for round_index in 0..partitions.len() {
            let request = request_for_round(&fixture, &manifest, round_index, accepted.as_deref());
            let prepared = if let Some(prior) = &accepted {
                identity
                    .prepare_signing_round_continuation(
                        policy,
                        request,
                        Arc::clone(prior),
                        round_limits(),
                    )
                    .unwrap()
            } else {
                identity
                    .prepare_signing_round_zero(policy, request, round_limits())
                    .unwrap()
            };
            assert_eq!(prepared.final_round(), round_index + 1 == partitions.len());
            assert_eq!(
                prepared
                    .member_reviews()
                    .map(|(ordinal, review)| (ordinal, review.payment().expect("payment fixture")))
                    .map(|(ordinal, _)| ordinal)
                    .collect::<Vec<_>>(),
                (partitions[round_index].0..partitions[round_index].1).collect::<Vec<_>>()
            );
            let expected_edges = manifest
                .edges()
                .iter()
                .filter(|edge| {
                    edge.child_ordinal() >= partitions[round_index].0
                        && edge.child_ordinal() < partitions[round_index].1
                })
                .map(|edge| {
                    if edge.parent_ordinal() < partitions[round_index].0 {
                        saw_prior_parent = true;
                    }
                    (
                        edge.parent_ordinal(),
                        edge.parent_pool(),
                        edge.parent_output_index(),
                    )
                })
                .collect::<Vec<_>>();
            let actual_edges = prepared
                .review()
                .verified_intermediates()
                .iter()
                .map(|item| (item.parent_ordinal(), item.pool(), item.action_index()))
                .collect::<Vec<_>>();
            assert_eq!(actual_edges, expected_edges);
            let expected_fee = fixture.validated
                [partitions[round_index].0 as usize..partitions[round_index].1 as usize]
                .iter()
                .map(|member| member.review().fee_zat)
                .sum::<u64>();
            assert_eq!(prepared.review().fee_zat(), expected_fee);
            assert_eq!(
                prepared
                    .review()
                    .pools()
                    .iter()
                    .map(SigningRoundPoolReview::net_zat)
                    .sum::<i128>(),
                i128::from(prepared.review().total_leaving_zat())
            );
            let candidate = prepared_prefix_for_graph_test(prepared);
            if let Some(prior) = &accepted {
                assert!(Arc::ptr_eq(
                    &prior.state.manifest,
                    &candidate.state.manifest
                ));
            }
            assert_eq!(candidate.accepted_round_index(), round_index as u32);
            assert_eq!(candidate.next_ordinal(), partitions[round_index].1);
            if let Some(digest) = previous_digest {
                assert_ne!(candidate.digest(), digest);
            }
            previous_digest = Some(candidate.digest());
            accepted = Some(Arc::new(candidate));
        }
        assert!(saw_prior_parent);

        let prior = accepted.unwrap();
        let unchanged = prior.digest();
        let mut skipped = request_for_round(&fixture, &manifest, 7, Some(&prior));
        // A request for an already accepted round is stale even when its
        // public prefix digest is current; the native prefix is unchanged.
        skipped = SigningRoundRequest::later(
            skipped.operation_id(),
            skipped.network(),
            skipped.account_commitment(),
            skipped.manifest_digest(),
            7,
            AcceptedPrefixDigest::new(prior.digest()),
            skipped.children().to_vec(),
        )
        .unwrap();
        assert!(matches!(
            identity.prepare_signing_round_continuation(
                policy,
                skipped,
                Arc::clone(&prior),
                round_limits(),
            ),
            Err(SigningRoundPrepareError::Binding)
        ));
        assert_eq!(prior.digest(), unchanged);
    }

    #[test]
    fn signing_round_continuation_rejects_forks_and_preserves_exact_prior() {
        let partitions = [(0, 1), (1, 3)];
        let (fixture, manifest) = fixture_partitioned_rounds("consolidation", 3, 2, &partitions);
        let identity =
            process_viewing_identity_from_raw_seed_for_test(NetworkId::Testnet, &[0; 32]).unwrap();
        let policy = SpendPolicy::provisional(NetworkId::Testnet);
        let first = request_for_round(&fixture, &manifest, 0, None);
        let prepared = identity
            .prepare_signing_round_zero(policy, first, round_limits())
            .unwrap();
        let prior = Arc::new(prepared_prefix_for_graph_test(prepared));
        let prior_digest = prior.digest();
        let prior_canonical = prior.state.inner.canonical_cbor().to_vec();
        let correct = request_for_round(&fixture, &manifest, 1, Some(&prior));

        let rejected = [
            SigningRoundRequest::later(
                LogicalOperationId::new([0x55; 32]),
                correct.network(),
                correct.account_commitment(),
                correct.manifest_digest(),
                1,
                AcceptedPrefixDigest::new(prior.digest()),
                correct.children().to_vec(),
            )
            .unwrap(),
            SigningRoundRequest::later(
                correct.operation_id(),
                correct.network(),
                correct.account_commitment(),
                vault_protocol::logical_manifest::LogicalManifestDigest::new([0x66; 32]),
                1,
                AcceptedPrefixDigest::new(prior.digest()),
                correct.children().to_vec(),
            )
            .unwrap(),
            SigningRoundRequest::later(
                correct.operation_id(),
                correct.network(),
                correct.account_commitment(),
                correct.manifest_digest(),
                1,
                AcceptedPrefixDigest::new([0x77; 32]),
                correct.children().to_vec(),
            )
            .unwrap(),
            SigningRoundRequest::later(
                correct.operation_id(),
                correct.network(),
                correct.account_commitment(),
                correct.manifest_digest(),
                2,
                AcceptedPrefixDigest::new(prior.digest()),
                correct.children().to_vec(),
            )
            .unwrap(),
        ];
        for request in rejected {
            assert!(matches!(
                identity.prepare_signing_round_continuation(
                    policy,
                    request,
                    Arc::clone(&prior),
                    round_limits(),
                ),
                Err(SigningRoundPrepareError::Binding)
            ));
            assert_eq!(prior.digest(), prior_digest);
            assert_eq!(prior.state.inner.canonical_cbor(), prior_canonical);
        }

        let prepared = identity
            .prepare_signing_round_continuation(policy, correct, Arc::clone(&prior), round_limits())
            .unwrap();
        assert!(Arc::ptr_eq(prepared.prior.as_ref().unwrap(), &prior));
        assert_eq!(prior.digest(), prior_digest);
        assert_eq!(prior.state.inner.canonical_cbor(), prior_canonical);
    }

    #[test]
    fn signing_round_rejects_nonzero_and_known_resource_overages_before_signing() {
        let (_fixture, request) = fixture_round("direct-canonical", 1, 0);
        let identity =
            process_viewing_identity_from_raw_seed_for_test(NetworkId::Testnet, &[0; 32]).unwrap();
        let child = request.children()[0].clone();
        let later = SigningRoundRequest::later(
            request.operation_id(),
            request.network(),
            request.account_commitment(),
            request.manifest_digest(),
            1,
            AcceptedPrefixDigest::new([7; 32]),
            vec![child],
        )
        .unwrap();
        assert!(matches!(
            identity.prepare_signing_round_zero(
                SpendPolicy::provisional(NetworkId::Testnet),
                later,
                round_limits(),
            ),
            Err(SigningRoundPrepareError::NotRoundZero)
        ));

        let (_fixture, request) = fixture_round("direct-canonical", 1, 0);
        let too_small = SigningRoundLimits::new(1, 4096, 1, 1, 8 * 1024 * 1024, 1).unwrap();
        assert!(matches!(
            identity.prepare_signing_round_zero(
                SpendPolicy::provisional(NetworkId::Testnet),
                request,
                too_small,
            ),
            Err(SigningRoundPrepareError::ResourceLimit)
        ));
    }

    #[test]
    fn signing_round_resource_limits_accept_exact_and_reject_one_less() {
        let (_fixture, request) = fixture_round("consolidation", 3, 2);
        let identity =
            process_viewing_identity_from_raw_seed_for_test(NetworkId::Testnet, &[0; 32]).unwrap();
        let prepared = identity
            .prepare_signing_round_zero(
                SpendPolicy::provisional(NetworkId::Testnet),
                request.clone(),
                round_limits(),
            )
            .unwrap();
        let members = prepared.state.members.len();
        let facts = prepared.state.members.iter().fold(0usize, |sum, member| {
            let crate::signing_member::ValidatedSigningMember::Payment(member) = member else {
                panic!("payment fixture");
            };
            let verified = member.verified_facts();
            sum + verified.shielded_inputs().len()
                + verified.shielded_outputs().len()
                + verified.transparent_inputs().len()
                + verified.transparent_outputs().len()
        });
        let signatures = prepared
            .state
            .members
            .iter()
            .map(|member| member.required_signatures().len())
            .sum::<usize>();
        let prefix_bytes = prepared.state.candidate.canonical_cbor().len();
        let aggregate_review_bytes = prepared
            .state
            .members
            .iter()
            .try_fold(prefix_bytes, |total, member| {
                total
                    .checked_add(
                        member
                            .review()
                            .payment()
                            .expect("payment fixture")
                            .resource_usage
                            .review_cbor_bytes as usize,
                    )
                    .and_then(|value| value.checked_add(164))
                    .and_then(|value| {
                        value.checked_add(member.required_signatures().len().checked_mul(5)?)
                    })
            })
            .and_then(|value| value.checked_add(prepared.state.review.pools().len() * 49))
            .and_then(|value| {
                value.checked_add(prepared.state.review.verified_intermediates().len() * 17)
            })
            .unwrap();
        let review_bytes =
            aggregate_review_bytes.max(member_resource_bytes(&prepared.state.members).unwrap());
        let exact = || {
            SigningRoundLimits::new(
                members,
                facts,
                signatures,
                prefix_bytes,
                review_bytes,
                members,
            )
            .unwrap()
        };
        assert!(
            identity
                .prepare_signing_round_zero(
                    SpendPolicy::provisional(NetworkId::Testnet),
                    request.clone(),
                    exact(),
                )
                .is_ok()
        );
        for limits in [
            SigningRoundLimits::new(
                members - 1,
                facts,
                signatures,
                prefix_bytes,
                review_bytes,
                members,
            )
            .unwrap(),
            SigningRoundLimits::new(
                members,
                facts - 1,
                signatures,
                prefix_bytes,
                review_bytes,
                members,
            )
            .unwrap(),
            SigningRoundLimits::new(
                members,
                facts,
                signatures - 1,
                prefix_bytes,
                review_bytes,
                members,
            )
            .unwrap(),
            SigningRoundLimits::new(
                members,
                facts,
                signatures,
                prefix_bytes - 1,
                review_bytes,
                members,
            )
            .unwrap(),
            SigningRoundLimits::new(
                members,
                facts,
                signatures,
                prefix_bytes,
                review_bytes - 1,
                members,
            )
            .unwrap(),
            SigningRoundLimits::new(
                members,
                facts,
                signatures,
                prefix_bytes,
                review_bytes,
                members - 1,
            )
            .unwrap(),
        ] {
            assert!(matches!(
                identity.prepare_signing_round_zero(
                    SpendPolicy::provisional(NetworkId::Testnet),
                    request.clone(),
                    limits,
                ),
                Err(SigningRoundPrepareError::ResourceLimit)
            ));
        }
    }

    #[test]
    fn shared_verifier_rejects_unobserved_binding_before_signing() {
        let (_fixture, request) = fixture_round("direct-canonical", 1, 0);
        let identity =
            process_viewing_identity_from_raw_seed_for_test(NetworkId::Testnet, &[0; 32]).unwrap();
        let prepared = identity
            .prepare_signing_round_zero(
                SpendPolicy::provisional(NetworkId::Testnet),
                request,
                round_limits(),
            )
            .unwrap();
        let mut wrong = prepared.review().binding();
        wrong.0[0] ^= 1;
        assert!(matches!(
            prepared.approve(wrong),
            Err(SigningRoundApprovalError::BindingMismatch)
        ));
    }

    #[test]
    fn future_round_parents_require_current_verified_ownership() {
        use vault_core::spend::OutputRole;
        use vault_core::{
            transparent_inputs::ReviewedTransparentOutput,
            transparent_inputs::TransparentOutputClassification,
        };
        use vault_core::{
            verified_graph::RetainedGraphFacts, verified_graph::RetainedShieldedOutput,
            verified_graph::RetainedTransparentOutput,
        };
        use vault_protocol::{
            AccountCommitment, PoolId, RequestDigest,
            logical_manifest::{LogicalManifestChild, LogicalManifestEdge, LogicalOperationId},
        };
        let account = AccountCommitment([3; 32]);
        let children = vec![
            LogicalManifestChild::new(0, RequestId::new([1; 32]), RequestDigest::new([2; 32])),
            LogicalManifestChild::new(1, RequestId::new([4; 32]), RequestDigest::new([5; 32])),
        ];
        let make_manifest = |pool| {
            LogicalSigningManifest::new(
                LogicalOperationId::new([9; 32]),
                NetworkId::Testnet,
                account,
                children.clone(),
                vec![
                    LogicalManifestRound::new(0, 0, 1),
                    LogicalManifestRound::new(1, 1, 2),
                ],
                vec![LogicalManifestEdge::new(0, pool, 0, 1, pool, 0)],
            )
            .unwrap()
        };
        let mut facts = RetainedGraphFacts {
            operation_id: LogicalOperationId::new([9; 32]),
            manifest_digest: make_manifest(PoolId::Transparent).digest(),
            network: NetworkId::Testnet,
            account_commitment: account,
            next_ordinal: 1,
            shielded_inputs: vec![],
            shielded_outputs: vec![],
            transparent_inputs: vec![],
            transparent_outputs: vec![RetainedTransparentOutput {
                ordinal: 0,
                parent_effect_hash: [7; 32],
                fact: ReviewedTransparentOutput {
                    action_index: 0,
                    value_zat: 50,
                    script_pubkey: vec![0x51],
                    classification: TransparentOutputClassification::External,
                },
            }],
            consumed_outputs: vec![],
        };
        let transparent = make_manifest(PoolId::Transparent);
        assert_eq!(
            reject_unproven_future_transparent_parents(
                &transparent,
                &transparent.rounds()[0],
                &facts
            ),
            Err(SigningRoundPrepareError::FutureTransparentDependencyUnproven)
        );
        facts.transparent_outputs[0].fact.classification =
            TransparentOutputClassification::OwnedExternal {
                pubkey: [2; 33],
                child_index: 0,
            };
        assert!(
            reject_unproven_future_transparent_parents(
                &transparent,
                &transparent.rounds()[0],
                &facts
            )
            .is_ok()
        );

        let orchard = make_manifest(PoolId::Orchard);
        facts.transparent_outputs.clear();
        facts.shielded_outputs.push(RetainedShieldedOutput {
            ordinal: 0,
            pool: PoolId::Orchard,
            action_index: 0,
            value_zat: 50,
            receiver: Some([8; 43]),
            role: Some(OutputRole::ExternalPayment),
            note_commitment: [6; 32],
        });
        assert_eq!(
            reject_unproven_future_transparent_parents(&orchard, &orchard.rounds()[0], &facts),
            Err(SigningRoundPrepareError::Graph)
        );
        facts.shielded_outputs[0].role = Some(OutputRole::OwnedExternalPayment);
        assert!(
            reject_unproven_future_transparent_parents(&orchard, &orchard.rounds()[0], &facts)
                .is_ok()
        );
    }
}
