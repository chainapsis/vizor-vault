//! Custody-free verification for canonical signing rounds.
//!
//! This facade validates exact Compact signing requests and response
//! cryptography. It grants no native approval, signing, original-PCZT
//! application, producer-completion, or publication authority.

use std::sync::Arc;
use zeroize::Zeroize;

use vault_protocol::{
    ActionSignature, MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES, PoolId, ReviewHash, SigningResponse,
    UrFragmentEncoder,
    logical_manifest::{LogicalManifestRound, LogicalSigningManifest},
    signing_round::{
        AcceptedPrefixDigest, SigningRoundRequest, SigningRoundResponse, SigningRoundResponseItem,
    },
};

struct BoundMemberResponse(SigningResponse);
impl Drop for BoundMemberResponse {
    fn drop(&mut self) {
        for signature in &mut self.0.signatures {
            signature.signature.zeroize();
        }
    }
}

pub use crate::signing_member::{SigningMemberReview, SigningPurpose};
use crate::{
    governance::prefix::{ComputedVotingPrefix, compute_voting_prefix},
    round_validation::ValidatedMember,
    signing_account::SigningAccountContext,
    signing_member::{MemberError, SigningMemberRef},
    spend::{OutputRole, ReviewPool, SpendError, SpendPolicy, transparent_change_index_unusual},
    transparent_inputs::TransparentOutputClassification,
    verified_graph::prefix::{ComputedNativePrefix, PrefixError, compute_prefix_round},
    verified_graph::{GraphCheckError, OrderedValidatedMember, RetainedGraphFacts},
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SigningRoundLimitError {
    Zero,
}

/// Explicit caller-supplied bounds for one verified round. This type has no
/// defaults and is not a product, wire, or persistence policy.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SigningRoundLimits {
    pub(crate) max_members: usize,
    pub(crate) max_facts: usize,
    pub(crate) max_signatures: usize,
    pub(crate) max_prefix_bytes: usize,
    pub(crate) max_review_bytes: usize,
    pub(crate) max_response_items: usize,
}

impl SigningRoundLimits {
    pub fn max_review_bytes(&self) -> usize {
        self.max_review_bytes
    }

    pub fn new(
        max_members: usize,
        max_facts: usize,
        max_signatures: usize,
        max_prefix_bytes: usize,
        max_review_bytes: usize,
        max_response_items: usize,
    ) -> Result<Self, SigningRoundLimitError> {
        if [
            max_members,
            max_facts,
            max_signatures,
            max_prefix_bytes,
            max_review_bytes,
            max_response_items,
        ]
        .contains(&0)
        {
            return Err(SigningRoundLimitError::Zero);
        }
        Ok(Self {
            max_members,
            max_facts,
            max_signatures,
            max_prefix_bytes,
            max_review_bytes,
            max_response_items,
        })
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SigningRoundReviewBinding(pub(crate) [u8; 32]);

impl SigningRoundReviewBinding {
    pub const fn as_bytes(&self) -> &[u8; 32] {
        &self.0
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SigningRoundPoolReview {
    pool: PoolId,
    input_zat: u64,
    owned_output_zat: u64,
    external_output_zat: u64,
    net_zat: i128,
}

impl SigningRoundPoolReview {
    pub const fn pool(&self) -> PoolId {
        self.pool
    }
    pub const fn input_zat(&self) -> u64 {
        self.input_zat
    }
    pub const fn owned_output_zat(&self) -> u64 {
        self.owned_output_zat
    }
    pub const fn external_output_zat(&self) -> u64 {
        self.external_output_zat
    }
    pub const fn net_zat(&self) -> i128 {
        self.net_zat
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SigningRoundVerifiedIntermediate {
    parent_ordinal: u32,
    pool: PoolId,
    action_index: u32,
    value_zat: u64,
}

impl SigningRoundVerifiedIntermediate {
    pub const fn parent_ordinal(&self) -> u32 {
        self.parent_ordinal
    }
    pub const fn pool(&self) -> PoolId {
        self.pool
    }
    pub const fn action_index(&self) -> u32 {
        self.action_index
    }
    pub const fn value_zat(&self) -> u64 {
        self.value_zat
    }
}

#[derive(Debug, PartialEq, Eq)]
pub struct SigningRoundReview {
    pub(crate) binding: SigningRoundReviewBinding,
    pools: Vec<SigningRoundPoolReview>,
    verified_intermediates: Vec<SigningRoundVerifiedIntermediate>,
    member_change_index_reviews: Vec<SigningRoundMemberChangeIndexReview>,
    fee_zat: u64,
    change_index_unusual: bool,
    total_leaving_zat: u64,
    voting: Option<SigningRoundVotingReview>,
}

/// Graph-context review fact for one payment member.
///
/// Unlike the member's transaction-local review candidate, this flag is false
/// when the unusual Internal-scope output is consumed anywhere in the verified
/// signing manifest, including a later round.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SigningRoundMemberChangeIndexReview {
    global_ordinal: u32,
    unusual: bool,
}

impl SigningRoundMemberChangeIndexReview {
    /// Constructs a frozen projection fact. Production instances are created
    /// by `aggregate_review`; this constructor also lets strict adapter tests
    /// exercise the exact cross-crate DTO without fabricating graph state.
    pub const fn new(global_ordinal: u32, unusual: bool) -> Self {
        Self {
            global_ordinal,
            unusual,
        }
    }

    pub const fn global_ordinal(&self) -> u32 {
        self.global_ordinal
    }

    pub const fn unusual(&self) -> bool {
        self.unusual
    }
}

#[derive(Debug, PartialEq, Eq)]
pub struct SigningRoundVotingReview {
    pub round_id: [u8; 32],
    pub round_name: String,
    pub snapshot_height: u32,
    pub hotkey_address: String,
    pub hotkey_receiver: [u8; 43],
    pub raw_amount_zat: u64,
    pub delegated_amount_zat: u64,
    pub ballot_count: u64,
}

impl SigningRoundReview {
    pub fn purpose(&self) -> SigningPurpose {
        if self.voting.is_some() {
            SigningPurpose::VotingDelegation
        } else {
            SigningPurpose::Payment
        }
    }
    pub fn voting_delegation(&self) -> Option<&SigningRoundVotingReview> {
        self.voting.as_ref()
    }
    pub const fn binding(&self) -> SigningRoundReviewBinding {
        self.binding
    }
    pub fn pools(&self) -> &[SigningRoundPoolReview] {
        &self.pools
    }
    pub fn verified_intermediates(&self) -> &[SigningRoundVerifiedIntermediate] {
        &self.verified_intermediates
    }
    pub fn member_change_index_reviews(&self) -> &[SigningRoundMemberChangeIndexReview] {
        &self.member_change_index_reviews
    }
    pub const fn fee_zat(&self) -> u64 {
        self.fee_zat
    }
    pub const fn change_index_unusual(&self) -> bool {
        self.change_index_unusual
    }
    pub const fn total_leaving_zat(&self) -> u64 {
        self.total_leaving_zat
    }
}

#[derive(Debug, PartialEq, Eq)]
pub enum SigningRoundPrepareError {
    NotRoundZero,
    Binding,
    MixedPurpose,
    Validation,
    ConsensusBranchExpiry,
    ExpiryOutOfRange,
    NetworkMismatch,
    UnsupportedSapling,
    ExternalSaplingRecipient,
    SaplingNewFunds,
    OrchardInflow,
    Graph,
    FutureTransparentDependencyUnproven,
    Conservation,
    ResourceLimit,
    Arithmetic,
}

#[derive(Debug, PartialEq, Eq)]
pub enum SigningRoundProjectionError {
    ResourceLimit,
    Protocol,
}

#[derive(Debug, PartialEq, Eq)]
pub enum SigningRoundVerificationError {
    Protocol,
    Binding,
    Coordinates,
    Signature,
    ResourceLimit,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SigningRoundResponseProjection {
    canonical_bytes: usize,
    fragment_count: usize,
}

impl SigningRoundResponseProjection {
    pub const fn canonical_bytes(&self) -> usize {
        self.canonical_bytes
    }
    pub const fn fragment_count(&self) -> usize {
        self.fragment_count
    }
}

pub(crate) struct RoundPrefixState {
    pub(crate) inner: ComputedPurposePrefix,
    pub(crate) manifest: Arc<LogicalSigningManifest>,
}

pub(crate) enum ComputedPurposePrefix {
    Payment(ComputedNativePrefix),
    VotingDelegation(ComputedVotingPrefix),
}
impl ComputedPurposePrefix {
    pub(crate) fn digest(&self) -> [u8; 32] {
        match self {
            Self::Payment(value) => value.digest(),
            Self::VotingDelegation(value) => value.digest(),
        }
    }
    pub(crate) fn canonical_cbor(&self) -> &[u8] {
        match self {
            Self::Payment(value) => value.canonical_cbor(),
            Self::VotingDelegation(value) => value.canonical_cbor(),
        }
    }
    pub(crate) fn accepted_round_index(&self) -> u32 {
        match self {
            Self::Payment(value) => value.accepted_round_index(),
            Self::VotingDelegation(value) => value.accepted_round_index(),
        }
    }
    pub(crate) fn next_ordinal(&self) -> u32 {
        match self {
            Self::Payment(value) => value.next_ordinal(),
            Self::VotingDelegation(value) => value.next_ordinal(),
        }
    }
}

/// Process-local verified continuation state. It cannot be decoded, imported,
/// serialized, or converted into native custody authority.
pub struct CustodyFreeVerifiedPrefix {
    pub(crate) state: Arc<RoundPrefixState>,
}

impl CustodyFreeVerifiedPrefix {
    pub fn digest(&self) -> [u8; 32] {
        self.state.inner.digest()
    }
}

pub(crate) struct PreparedRoundState {
    pub(crate) request: SigningRoundRequest,
    pub(crate) members: Vec<ValidatedMember>,
    pub(crate) candidate: ComputedPurposePrefix,
    pub(crate) prior: Option<Arc<RoundPrefixState>>,
    pub(crate) review: SigningRoundReview,
    pub(crate) limits: SigningRoundLimits,
}

/// Exact validated Compact request state without signing authority.
pub struct PreparedCustodyFreeRound {
    pub(crate) state: PreparedRoundState,
}

impl PreparedCustodyFreeRound {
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
    /// Returns the already-validated member review hashes in canonical member
    /// order. These request-bound facts carry no signing or publication
    /// authority.
    pub fn member_review_hashes(&self) -> impl ExactSizeIterator<Item = (u32, ReviewHash)> + '_ {
        self.state
            .members
            .iter()
            .zip(self.state.request.children())
            .map(|(member, child)| (child.global_ordinal(), *member.review_hash()))
    }
    pub fn response_projection(
        &self,
        fragment_data_bytes: usize,
    ) -> Result<SigningRoundResponseProjection, SigningRoundProjectionError> {
        self.state.response_projection(fragment_data_bytes)
    }
    pub fn verify_response(
        self,
        canonical_response: &[u8],
    ) -> Result<VerifiedCustodyFreeRound, SigningRoundVerificationError> {
        self.state.verify_response(canonical_response)
    }
}

/// A response verified for the exact retained Compact request and graph state.
/// This is not producer-original completion or native publication authority.
pub struct VerifiedCustodyFreeRound {
    response: SigningRoundResponse,
    prefix: CustodyFreeVerifiedPrefix,
}

impl VerifiedCustodyFreeRound {
    pub fn response(&self) -> &SigningRoundResponse {
        &self.response
    }
    pub fn prefix(&self) -> &CustodyFreeVerifiedPrefix {
        &self.prefix
    }
    pub fn into_parts(self) -> (SigningRoundResponse, CustodyFreeVerifiedPrefix) {
        (self.response, self.prefix)
    }
}

pub fn prepare_round_zero(
    context: &SigningAccountContext,
    policy: SpendPolicy,
    request: SigningRoundRequest,
    limits: SigningRoundLimits,
) -> Result<PreparedCustodyFreeRound, SigningRoundPrepareError> {
    prepare_round(context, policy, request, None, limits)
        .map(|state| PreparedCustodyFreeRound { state })
}

pub fn prepare_round_continuation(
    context: &SigningAccountContext,
    policy: SpendPolicy,
    request: SigningRoundRequest,
    prior: Arc<CustodyFreeVerifiedPrefix>,
    limits: SigningRoundLimits,
) -> Result<PreparedCustodyFreeRound, SigningRoundPrepareError> {
    prepare_round(
        context,
        policy,
        request,
        Some(Arc::clone(&prior.state)),
        limits,
    )
    .map(|state| PreparedCustodyFreeRound { state })
}

pub(crate) fn prepare_round(
    context: &SigningAccountContext,
    policy: SpendPolicy,
    request: SigningRoundRequest,
    prior: Option<Arc<RoundPrefixState>>,
    limits: SigningRoundLimits,
) -> Result<PreparedRoundState, SigningRoundPrepareError> {
    match &prior {
        None if request.round_index() == 0
            && request.expected_prefix_digest().is_none()
            && request.manifest().is_some() => {}
        None => return Err(SigningRoundPrepareError::NotRoundZero),
        Some(prefix)
            if request.manifest().is_none()
                && request.round_index()
                    == prefix
                        .inner
                        .accepted_round_index()
                        .checked_add(1)
                        .ok_or(SigningRoundPrepareError::Arithmetic)?
                && request.expected_prefix_digest()
                    == Some(AcceptedPrefixDigest::new(prefix.inner.digest())) => {}
        Some(_) => return Err(SigningRoundPrepareError::Binding),
    }
    if request.network() != policy.network || request.network() != context.account_export().network
    {
        return Err(SigningRoundPrepareError::NetworkMismatch);
    }
    if request.account_commitment() != context.account_export().account_commitment {
        return Err(SigningRoundPrepareError::Binding);
    }
    if request.children().len() > limits.max_members
        || request.children().len() > limits.max_response_items
    {
        return Err(SigningRoundPrepareError::ResourceLimit);
    }
    let manifest = match &prior {
        Some(prefix) => prefix.manifest.as_ref(),
        None => request
            .manifest()
            .ok_or(SigningRoundPrepareError::Binding)?,
    };
    request
        .validate_against_manifest(manifest)
        .map_err(|_| SigningRoundPrepareError::Binding)?;
    let round = manifest
        .rounds()
        .get(
            usize::try_from(request.round_index())
                .map_err(|_| SigningRoundPrepareError::Binding)?,
        )
        .ok_or(SigningRoundPrepareError::Binding)?;
    if round.start_ordinal()
        != prior
            .as_deref()
            .map_or(0, |prefix| prefix.inner.next_ordinal())
    {
        return Err(SigningRoundPrepareError::Binding);
    }
    let mut members = Vec::new();
    members
        .try_reserve_exact(request.children().len())
        .map_err(|_| SigningRoundPrepareError::ResourceLimit)?;
    for child in request.children() {
        members.push(
            ValidatedMember::validate(context, policy, child.request())
                .map_err(map_member_prepare_error)?,
        );
    }
    let fact_count = members
        .iter()
        .try_fold(0usize, |sum, member| sum.checked_add(member.fact_count()?))
        .ok_or(SigningRoundPrepareError::Arithmetic)?;
    let signature_count = members
        .iter()
        .try_fold(0usize, |sum, member| {
            sum.checked_add(member.required_signatures().len())
        })
        .ok_or(SigningRoundPrepareError::Arithmetic)?;
    if fact_count > limits.max_facts || !signature_count_fits(signature_count, &limits) {
        return Err(SigningRoundPrepareError::ResourceLimit);
    }
    if member_resource_bytes(&members)? > limits.max_review_bytes {
        return Err(SigningRoundPrepareError::ResourceLimit);
    }
    let mut refs = Vec::new();
    refs.try_reserve_exact(members.len())
        .map_err(|_| SigningRoundPrepareError::ResourceLimit)?;
    for (child, validated) in request.children().iter().zip(&members) {
        refs.push((child.global_ordinal(), SigningMemberRef::from(validated)));
    }
    let (candidate, review) = compute_candidate_review(
        &request,
        manifest,
        round,
        prior.as_deref().map(|prefix| &prefix.inner),
        &refs,
        &limits,
    )?;
    Ok(PreparedRoundState {
        request,
        members,
        candidate,
        prior,
        review,
        limits,
    })
}

fn signature_count_fits(signature_count: usize, limits: &SigningRoundLimits) -> bool {
    signature_count <= limits.max_signatures
        && signature_count <= MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES
}

impl PreparedRoundState {
    pub(crate) fn round_count(&self) -> usize {
        self.prior
            .as_deref()
            .map(|prefix| prefix.manifest.as_ref())
            .or_else(|| self.request.manifest())
            .map_or(0, |manifest| manifest.rounds().len())
    }

    pub(crate) fn final_round(&self) -> bool {
        usize::try_from(self.request.round_index())
            .ok()
            .and_then(|index| index.checked_add(1))
            .is_some_and(|next| next == self.round_count())
    }

    pub(crate) fn member_reviews(
        &self,
    ) -> impl ExactSizeIterator<Item = (u32, SigningMemberReview<'_>)> {
        self.members
            .iter()
            .zip(self.request.children())
            .map(|(member, child)| (child.global_ordinal(), member.review()))
    }

    pub(crate) fn response_projection(
        &self,
        fragment_data_bytes: usize,
    ) -> Result<SigningRoundResponseProjection, SigningRoundProjectionError> {
        let mut items = Vec::new();
        items
            .try_reserve_exact(self.members.len())
            .map_err(|_| SigningRoundProjectionError::ResourceLimit)?;
        for member in &self.members {
            let mut signatures = Vec::new();
            signatures
                .try_reserve_exact(member.required_signatures().len())
                .map_err(|_| SigningRoundProjectionError::ResourceLimit)?;
            for location in member.required_signatures() {
                signatures.push(ActionSignature {
                    pool: pool_from_review(location.pool)
                        .map_err(|_| SigningRoundProjectionError::Protocol)?,
                    action_index: location.action_index,
                    signature: [0; 64],
                });
            }
            items.push(SigningRoundResponseItem::new(signatures));
        }
        let mut scopes = std::collections::BTreeSet::new();
        for member in &self.members {
            scopes.extend(
                member
                    .sapling_scopes()
                    .map_err(|_| SigningRoundProjectionError::Protocol)?,
            );
        }
        // Nonsecret fixed-length placeholders only. Projection reads no seed
        // or nsk, and grants no signing/key authority.
        let keys = scopes
            .into_iter()
            .map(|scope| vault_protocol::ScopedSaplingProofKey::from_bytes(scope, &[0; 64]))
            .collect::<Result<Vec<_>, _>>()
            .map_err(|_| SigningRoundProjectionError::Protocol)?;
        let response = SigningRoundResponse::new_with_sapling_proof_keys(
            &self.request,
            ReviewHash::new(*self.review.binding.as_bytes()),
            AcceptedPrefixDigest::new(self.candidate.digest()),
            items,
            keys,
        )
        .map_err(|_| SigningRoundProjectionError::Protocol)?;
        let canonical_bytes = response
            .encode_sensitive()
            .map_err(|_| SigningRoundProjectionError::Protocol)?
            .len();
        let encoder = UrFragmentEncoder::for_signing_round_response(&response, fragment_data_bytes)
            .map_err(|_| SigningRoundProjectionError::Protocol)?;
        Ok(SigningRoundResponseProjection {
            canonical_bytes,
            fragment_count: encoder.fragment_count(),
        })
    }

    fn verify_response(
        self,
        canonical_response: &[u8],
    ) -> Result<VerifiedCustodyFreeRound, SigningRoundVerificationError> {
        let response = SigningRoundResponse::decode(canonical_response)
            .map_err(|_| SigningRoundVerificationError::Protocol)?;
        response
            .verify_binding(
                &self.request,
                ReviewHash::new(*self.review.binding.as_bytes()),
                AcceptedPrefixDigest::new(self.candidate.digest()),
            )
            .map_err(|_| SigningRoundVerificationError::Binding)?;
        if response.children().len() != self.members.len() {
            return Err(SigningRoundVerificationError::Coordinates);
        }
        let mut scopes = std::collections::BTreeSet::new();
        for member in &self.members {
            scopes.extend(
                member
                    .sapling_scopes()
                    .map_err(|_| SigningRoundVerificationError::Binding)?,
            );
        }
        if scopes
            .into_iter()
            .ne(response.sapling_proof_keys().iter().map(|key| key.scope()))
        {
            return Err(SigningRoundVerificationError::Binding);
        }
        for member in &self.members {
            member
                .verify_sapling_proof_keys(response.sapling_proof_keys())
                .map_err(|_| SigningRoundVerificationError::Binding)?;
        }
        for ((item, member), child) in response
            .children()
            .iter()
            .zip(&self.members)
            .zip(self.request.children())
        {
            let request = child.request();
            let member_response = BoundMemberResponse(
                SigningResponse::new(
                    request.request_id,
                    request.account_commitment,
                    request.request_digest,
                    *member.review_hash(),
                    item.signatures().to_vec(),
                )
                .map_err(|_| SigningRoundVerificationError::Coordinates)?,
            );
            member.verify_response(&member_response.0).map_err(|error| match error {
                MemberError::Spend(SpendError::ReviewBinding | SpendError::MissingSignature { .. })
                | MemberError::Voting(crate::governance::GovernanceValidationError::Request) => SigningRoundVerificationError::Coordinates,
                MemberError::Spend(SpendError::Overflow) => SigningRoundVerificationError::ResourceLimit,
                error if error.is_resource() => SigningRoundVerificationError::ResourceLimit,
                _ => SigningRoundVerificationError::Signature,
            })?;
        }
        let manifest = match self.prior {
            Some(prefix) => Arc::clone(&prefix.manifest),
            None => Arc::new(
                self.request
                    .into_round_zero_manifest()
                    .map_err(|_| SigningRoundVerificationError::Binding)?,
            ),
        };
        Ok(VerifiedCustodyFreeRound {
            response,
            prefix: CustodyFreeVerifiedPrefix {
                state: Arc::new(RoundPrefixState {
                    inner: self.candidate,
                    manifest,
                }),
            },
        })
    }
}

pub(crate) fn member_resource_bytes(
    members: &[ValidatedMember],
) -> Result<usize, SigningRoundPrepareError> {
    members
        .iter()
        .try_fold(0usize, |total, member| {
            total.checked_add(member.resource_bytes()?)
        })
        .ok_or(SigningRoundPrepareError::Arithmetic)
}

pub(crate) fn map_prefix_prepare_error(error: PrefixError) -> SigningRoundPrepareError {
    match error {
        PrefixError::EncodingBound
        | PrefixError::GrowthOverflow
        | PrefixError::Graph(GraphCheckError::GrowthOverflow) => {
            SigningRoundPrepareError::ResourceLimit
        }
        _ => SigningRoundPrepareError::Graph,
    }
}

pub(crate) fn spend_error_is_resource(error: &SpendError) -> bool {
    matches!(
        error,
        SpendError::ResourceBytes(_)
            | SpendError::ResourceCollections
            | SpendError::ResourceActions
            | SpendError::ResourceSignatures
            | SpendError::ResourceReviewItems
            | SpendError::ResourceReviewBytes
            | SpendError::ResourceAddress
    )
}

pub(crate) fn map_member_prepare_error(error: MemberError) -> SigningRoundPrepareError {
    use crate::spend::SpendError;
    match error {
        MemberError::Spend(SpendError::ConsensusBranchExpiry) => {
            SigningRoundPrepareError::ConsensusBranchExpiry
        }
        MemberError::Spend(SpendError::ExpiryOutOfRange) => {
            SigningRoundPrepareError::ExpiryOutOfRange
        }
        MemberError::Spend(SpendError::NetworkMismatch) => {
            SigningRoundPrepareError::NetworkMismatch
        }
        MemberError::Spend(SpendError::SaplingExternalRecipient) => {
            SigningRoundPrepareError::ExternalSaplingRecipient
        }
        MemberError::Spend(SpendError::SaplingNewFunds) => {
            SigningRoundPrepareError::SaplingNewFunds
        }
        MemberError::Spend(SpendError::UnsupportedSapling) => {
            SigningRoundPrepareError::UnsupportedSapling
        }
        MemberError::Spend(SpendError::OrchardInflow) => SigningRoundPrepareError::OrchardInflow,
        MemberError::Spend(
            SpendError::AccountMismatch
            | SpendError::SeedMismatch
            | SpendError::ReviewBinding
            | SpendError::InvalidCommitment(_)
            | SpendError::TransparentInput(_),
        )
        | MemberError::Voting(crate::governance::GovernanceValidationError::Account) => {
            SigningRoundPrepareError::Binding
        }
        error if error.is_resource() => SigningRoundPrepareError::ResourceLimit,
        _ => SigningRoundPrepareError::Validation,
    }
}

pub(crate) fn reject_unproven_future_transparent_parents(
    manifest: &vault_protocol::logical_manifest::LogicalSigningManifest,
    round: &vault_protocol::logical_manifest::LogicalManifestRound,
    facts: &RetainedGraphFacts,
) -> Result<(), SigningRoundPrepareError> {
    for edge in manifest.edges().iter().filter(|edge| {
        edge.parent_ordinal() >= round.start_ordinal()
            && edge.parent_ordinal() < round.end_ordinal_exclusive()
            && edge.child_ordinal() >= round.end_ordinal_exclusive()
    }) {
        if edge.parent_pool() == PoolId::Transparent {
            let output = facts
                .transparent_outputs
                .iter()
                .find(|output| {
                    output.ordinal == edge.parent_ordinal()
                        && output.fact.action_index == edge.parent_output_index()
                })
                .ok_or(SigningRoundPrepareError::Graph)?;
            if output.fact.value_zat == 0
                || matches!(
                    output.fact.classification,
                    TransparentOutputClassification::External
                )
            {
                return Err(SigningRoundPrepareError::FutureTransparentDependencyUnproven);
            }
        } else {
            let output = facts
                .shielded_outputs
                .iter()
                .find(|output| {
                    output.ordinal == edge.parent_ordinal()
                        && output.pool == edge.parent_pool()
                        && output.action_index == edge.parent_output_index()
                })
                .ok_or(SigningRoundPrepareError::Graph)?;
            if output.value_zat == 0
                || output.receiver.is_none()
                || !matches!(
                    output.role,
                    Some(OutputRole::OwnedExternalPayment | OutputRole::OwnedInternal)
                )
            {
                return Err(SigningRoundPrepareError::Graph);
            }
        }
    }
    Ok(())
}

pub(crate) fn enforce_future_parent_ownership(
    manifest: &LogicalSigningManifest,
    round: &LogicalManifestRound,
    facts: &RetainedGraphFacts,
) -> Result<(), SigningRoundPrepareError> {
    #[cfg(test)]
    if SKIP_NEXT_PREPARE_FUTURE_PARENT_GUARD.with(|skip| skip.replace(false)) {
        return Ok(());
    }
    reject_unproven_future_transparent_parents(manifest, round, facts)
}

/// The same current-round owner computes a prefix and review for one closed
/// purpose. Nominal governance values never enter the payment graph.
pub(crate) fn compute_candidate_review(
    request: &SigningRoundRequest,
    manifest: &LogicalSigningManifest,
    round: &LogicalManifestRound,
    prior: Option<&ComputedPurposePrefix>,
    members: &[(u32, SigningMemberRef<'_>)],
    limits: &SigningRoundLimits,
) -> Result<(ComputedPurposePrefix, SigningRoundReview), SigningRoundPrepareError> {
    use sha2::{Digest, Sha256};
    let first = members.first().ok_or(SigningRoundPrepareError::Binding)?;
    match first.1 {
        SigningMemberRef::Payment(_) => {
            let prior = match prior {
                None => None,
                Some(ComputedPurposePrefix::Payment(value)) => Some(value),
                Some(_) => return Err(SigningRoundPrepareError::MixedPurpose),
            };
            let mut refs = Vec::new();
            refs.try_reserve_exact(members.len())
                .map_err(|_| SigningRoundPrepareError::ResourceLimit)?;
            for (ordinal, member) in members {
                let SigningMemberRef::Payment(validated) = member else {
                    return Err(SigningRoundPrepareError::MixedPurpose);
                };
                refs.push(OrderedValidatedMember {
                    global_ordinal: *ordinal,
                    validated,
                });
            }
            let candidate =
                compute_prefix_round(manifest, round, prior, &refs, limits.max_prefix_bytes)
                    .map_err(map_prefix_prepare_error)?;
            enforce_future_parent_ownership(manifest, round, candidate.graph())?;
            let review = aggregate_review(request, manifest, round, &candidate, &refs, limits)?;
            Ok((ComputedPurposePrefix::Payment(candidate), review))
        }
        SigningMemberRef::VotingDelegation(_) => {
            let prior = match prior {
                None => None,
                Some(ComputedPurposePrefix::VotingDelegation(value)) => Some(value),
                Some(_) => return Err(SigningRoundPrepareError::MixedPurpose),
            };
            let mut refs = Vec::new();
            refs.try_reserve_exact(members.len())
                .map_err(|_| SigningRoundPrepareError::ResourceLimit)?;
            for (ordinal, member) in members {
                let SigningMemberRef::VotingDelegation(validated) = member else {
                    return Err(SigningRoundPrepareError::MixedPurpose);
                };
                refs.push((*ordinal, *validated));
            }
            let candidate = compute_voting_prefix(manifest, round, prior, &refs, limits)?;
            let mut raw_amount_zat = 0u64;
            let mut delegated_amount_zat = 0u64;
            let mut ballot_count = 0u64;
            for (_, member) in &refs {
                raw_amount_zat = raw_amount_zat
                    .checked_add(member.review().raw_amount_zat)
                    .filter(|v| *v <= crate::governance::MAX_MONEY)
                    .ok_or(SigningRoundPrepareError::Arithmetic)?;
                delegated_amount_zat = delegated_amount_zat
                    .checked_add(member.review().delegated_amount_zat)
                    .filter(|v| *v <= crate::governance::MAX_MONEY)
                    .ok_or(SigningRoundPrepareError::Arithmetic)?;
                ballot_count = ballot_count
                    .checked_add(member.review().ballot_count)
                    .ok_or(SigningRoundPrepareError::Arithmetic)?;
            }
            let mut hash = Sha256::new();
            hash.update(b"zcash-offline-signer/native-voting-round-review/v1\0");
            hash.update(request.operation_id().as_bytes());
            hash.update(request.round_digest().as_bytes());
            hash.update(candidate.digest());
            hash.update(raw_amount_zat.to_be_bytes());
            hash.update(delegated_amount_zat.to_be_bytes());
            hash.update(ballot_count.to_be_bytes());
            let first = refs[0].1.review();
            let review = SigningRoundReview {
                binding: SigningRoundReviewBinding(hash.finalize().into()),
                pools: Vec::new(),
                verified_intermediates: Vec::new(),
                member_change_index_reviews: Vec::new(),
                fee_zat: 0,
                change_index_unusual: false,
                total_leaving_zat: 0,
                voting: Some(SigningRoundVotingReview {
                    round_id: first.round_id,
                    round_name: first.round_name.clone(),
                    snapshot_height: first.snapshot_height,
                    hotkey_address: first.hotkey_address.clone(),
                    hotkey_receiver: first.hotkey_receiver,
                    raw_amount_zat,
                    delegated_amount_zat,
                    ballot_count,
                }),
            };
            Ok((ComputedPurposePrefix::VotingDelegation(candidate), review))
        }
    }
}

#[cfg(test)]
thread_local! {
    static SKIP_NEXT_PREPARE_FUTURE_PARENT_GUARD: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

#[cfg(test)]
pub(crate) fn skip_next_prepare_future_parent_guard_for_test() {
    SKIP_NEXT_PREPARE_FUTURE_PARENT_GUARD.with(|skip| skip.set(true));
}

pub(crate) fn aggregate_review(
    request: &SigningRoundRequest,
    manifest: &LogicalSigningManifest,
    round: &LogicalManifestRound,
    candidate: &ComputedNativePrefix,
    members: &[OrderedValidatedMember<'_>],
    limits: &SigningRoundLimits,
) -> Result<SigningRoundReview, SigningRoundPrepareError> {
    use sha2::{Digest as _, Sha256};
    let mut inputs = [0u64; 4];
    let mut owned = [0u64; 4];
    let mut external = [0u64; 4];
    let mut fee = 0u64;
    let mut change_index_unusual = false;
    let mut member_change_index_reviews = Vec::new();
    member_change_index_reviews
        .try_reserve_exact(members.len())
        .map_err(|_| SigningRoundPrepareError::ResourceLimit)?;
    let current_child_edges = manifest.edges().iter().filter(|edge| {
        edge.child_ordinal() >= round.start_ordinal()
            && edge.child_ordinal() < round.end_ordinal_exclusive()
    });
    let same_round_edges = current_child_edges.clone().filter(|edge| {
        edge.parent_ordinal() >= round.start_ordinal()
            && edge.parent_ordinal() < round.end_ordinal_exclusive()
    });
    for member in members {
        let mut member_change_index_unusual = false;
        fee = fee
            .checked_add(member.validated.review().fee_zat)
            .ok_or(SigningRoundPrepareError::Arithmetic)?;
        let facts = member.validated.verified_facts();
        for input in facts.shielded_inputs() {
            let index = pool_index(pool_from_review(input.pool())?)?;
            inputs[index] = inputs[index]
                .checked_add(input.value_zat())
                .ok_or(SigningRoundPrepareError::Arithmetic)?;
        }
        for input in facts.transparent_inputs() {
            let index = pool_index(PoolId::Transparent)?;
            inputs[index] = inputs[index]
                .checked_add(input.value_zat)
                .ok_or(SigningRoundPrepareError::Arithmetic)?;
        }
        for output in facts.shielded_outputs() {
            let index = pool_index(pool_from_review(output.pool())?)?;
            match output.role() {
                Some(OutputRole::ExternalPayment) => {
                    external[index] = external[index]
                        .checked_add(output.value_zat())
                        .ok_or(SigningRoundPrepareError::Arithmetic)?
                }
                Some(OutputRole::OwnedExternalPayment | OutputRole::OwnedInternal) => {
                    owned[index] = owned[index]
                        .checked_add(output.value_zat())
                        .ok_or(SigningRoundPrepareError::Arithmetic)?
                }
                None => {}
            }
        }
        for output in facts.transparent_outputs() {
            let index = pool_index(PoolId::Transparent)?;
            let consumed = same_round_edges.clone().any(|edge| {
                edge.parent_ordinal() == member.global_ordinal
                    && edge.parent_pool() == PoolId::Transparent
                    && edge.parent_output_index() == output.action_index
            });
            match output.classification {
                TransparentOutputClassification::External if consumed => {
                    owned[index] = owned[index]
                        .checked_add(output.value_zat)
                        .ok_or(SigningRoundPrepareError::Arithmetic)?
                }
                TransparentOutputClassification::External => {
                    external[index] = external[index]
                        .checked_add(output.value_zat)
                        .ok_or(SigningRoundPrepareError::Arithmetic)?
                }
                TransparentOutputClassification::OwnedExternal { .. }
                | TransparentOutputClassification::VerifiedChange { .. } => {
                    owned[index] = owned[index]
                        .checked_add(output.value_zat)
                        .ok_or(SigningRoundPrepareError::Arithmetic)?
                }
            }
            let consumed_anywhere = manifest.edges().iter().any(|edge| {
                edge.parent_ordinal() == member.global_ordinal
                    && edge.parent_pool() == PoolId::Transparent
                    && edge.parent_output_index() == output.action_index
            });
            if terminal_transparent_change_index_unusual(output, consumed_anywhere) {
                member_change_index_unusual = true;
                change_index_unusual = true;
            }
        }
        member_change_index_reviews.push(SigningRoundMemberChangeIndexReview {
            global_ordinal: member.global_ordinal,
            unusual: member_change_index_unusual,
        });
    }
    let mut pools_ids = vec![PoolId::Transparent, PoolId::Orchard, PoolId::Ironwood];
    if members.iter().any(|member| {
        member
            .validated
            .review()
            .inputs
            .iter()
            .any(|input| input.pool == ReviewPool::Sapling)
    }) {
        pools_ids.insert(1, PoolId::Sapling);
    }
    let mut pools = Vec::new();
    pools
        .try_reserve_exact(pools_ids.len())
        .map_err(|_| SigningRoundPrepareError::ResourceLimit)?;
    let mut signed_sum = 0i128;
    let mut external_sum = 0u64;
    for pool in pools_ids {
        let index = pool_index(pool)?;
        let net = i128::from(inputs[index]) - i128::from(owned[index]);
        signed_sum = signed_sum
            .checked_add(net)
            .ok_or(SigningRoundPrepareError::Arithmetic)?;
        external_sum = external_sum
            .checked_add(external[index])
            .ok_or(SigningRoundPrepareError::Arithmetic)?;
        pools.push(SigningRoundPoolReview {
            pool,
            input_zat: inputs[index],
            owned_output_zat: owned[index],
            external_output_zat: external[index],
            net_zat: net,
        });
    }
    let total_leaving = external_sum
        .checked_add(fee)
        .ok_or(SigningRoundPrepareError::Arithmetic)?;
    if signed_sum != i128::from(total_leaving) {
        return Err(SigningRoundPrepareError::Conservation);
    }
    let mut verified_intermediates = Vec::new();
    verified_intermediates
        .try_reserve_exact(current_child_edges.clone().count())
        .map_err(|_| SigningRoundPrepareError::ResourceLimit)?;
    for edge in current_child_edges {
        let pool = edge.parent_pool();
        let value_zat = if pool == PoolId::Transparent {
            candidate
                .graph()
                .transparent_outputs
                .iter()
                .find(|output| {
                    output.ordinal == edge.parent_ordinal()
                        && output.fact.action_index == edge.parent_output_index()
                })
                .map(|output| output.fact.value_zat)
        } else {
            candidate
                .graph()
                .shielded_outputs
                .iter()
                .find(|output| {
                    output.ordinal == edge.parent_ordinal()
                        && output.pool == pool
                        && output.action_index == edge.parent_output_index()
                })
                .map(|output| output.value_zat)
        }
        .ok_or(SigningRoundPrepareError::Graph)?;
        verified_intermediates.push(SigningRoundVerifiedIntermediate {
            parent_ordinal: edge.parent_ordinal(),
            pool,
            action_index: edge.parent_output_index(),
            value_zat,
        });
    }
    let review_bytes = members
        .iter()
        .try_fold(candidate.canonical_cbor().len(), |total, member| {
            total
                .checked_add(member.validated.review().resource_usage.review_cbor_bytes as usize)
                .and_then(|value| value.checked_add(164))
                .and_then(|value| {
                    value.checked_add(
                        member
                            .validated
                            .required_signatures()
                            .len()
                            .checked_mul(5)?,
                    )
                })
        })
        .and_then(|value| value.checked_add(pools.len().checked_mul(49)?))
        .and_then(|value| value.checked_add(verified_intermediates.len().checked_mul(17)?))
        .ok_or(SigningRoundPrepareError::Arithmetic)?;
    if review_bytes > limits.max_review_bytes {
        return Err(SigningRoundPrepareError::ResourceLimit);
    }
    let mut hash = Sha256::new();
    hash.update(b"zcash-offline-signer/native-signing-round-review/v1\0");
    hash.update(request.operation_id().as_bytes());
    hash.update([request.network() as u8]);
    hash.update(request.account_commitment().as_bytes());
    hash.update(request.manifest_digest().as_bytes());
    hash.update(request.round_index().to_be_bytes());
    hash.update(request.round_digest().as_bytes());
    hash.update(candidate.digest());
    hash.update(fee.to_be_bytes());
    hash.update(total_leaving.to_be_bytes());
    for pool in &pools {
        hash.update([pool.pool as u8]);
        hash.update(pool.input_zat.to_be_bytes());
        hash.update(pool.owned_output_zat.to_be_bytes());
        hash.update(pool.external_output_zat.to_be_bytes());
        hash.update(pool.net_zat.to_be_bytes());
    }
    for intermediate in &verified_intermediates {
        hash.update(intermediate.parent_ordinal.to_be_bytes());
        hash.update([intermediate.pool as u8]);
        hash.update(intermediate.action_index.to_be_bytes());
        hash.update(intermediate.value_zat.to_be_bytes());
    }
    for member in members {
        hash.update(member.global_ordinal.to_be_bytes());
        hash.update(member.validated.request_id().as_bytes());
        hash.update(member.validated.request_digest().as_bytes());
        hash.update(member.validated.review_hash().as_bytes());
        hash.update(member.validated.effect_hash());
        hash.update(member.validated.shielded_sighash());
        for location in member.validated.required_signatures() {
            hash.update([pool_from_review(location.pool)? as u8]);
            hash.update(location.action_index.to_be_bytes());
        }
        for output in member
            .validated
            .review()
            .outputs
            .iter()
            .filter(|output| output.pool == ReviewPool::Transparent || output.amount_zat != 0)
        {
            hash.update(output.address.as_bytes());
            if let Some(memo) = &output.memo {
                hash.update(memo);
            }
        }
    }
    Ok(SigningRoundReview {
        binding: SigningRoundReviewBinding(hash.finalize().into()),
        pools,
        verified_intermediates,
        member_change_index_reviews,
        fee_zat: fee,
        change_index_unusual,
        total_leaving_zat: total_leaving,
        voting: None,
    })
}

fn terminal_transparent_change_index_unusual(
    output: &crate::transparent_inputs::ReviewedTransparentOutput,
    consumed_anywhere: bool,
) -> bool {
    !consumed_anywhere && transparent_change_index_unusual(output)
}

pub(crate) fn pool_from_review(
    pool: crate::spend::ReviewPool,
) -> Result<PoolId, SigningRoundPrepareError> {
    match pool {
        crate::spend::ReviewPool::Transparent => Ok(PoolId::Transparent),
        crate::spend::ReviewPool::Orchard => Ok(PoolId::Orchard),
        crate::spend::ReviewPool::Ironwood => Ok(PoolId::Ironwood),
        crate::spend::ReviewPool::Sapling => Ok(PoolId::Sapling),
    }
}

fn pool_index(pool: PoolId) -> Result<usize, SigningRoundPrepareError> {
    match pool {
        PoolId::Transparent => Ok(0),
        PoolId::Sapling => Ok(1),
        PoolId::Orchard => Ok(2),
        PoolId::Ironwood => Ok(3),
    }
}

#[cfg(test)]
mod budget_tests {
    use super::*;

    fn internal_change(child_index: u32) -> crate::transparent_inputs::ReviewedTransparentOutput {
        crate::transparent_inputs::ReviewedTransparentOutput {
            action_index: 0,
            value_zat: 1,
            script_pubkey: vec![0x51],
            classification: TransparentOutputClassification::VerifiedChange {
                pubkey: [0x02; 33],
                scope: crate::transparent_inputs::TransparentInputScope::Internal,
                child_index,
            },
        }
    }

    fn limits(max_signatures: usize) -> SigningRoundLimits {
        SigningRoundLimits::new(40, 1, max_signatures, 1, 1, 40).unwrap()
    }

    #[test]
    fn signature_count_obeys_caller_and_protocol_limits() {
        assert!(signature_count_fits(95, &limits(96)));
        assert!(signature_count_fits(96, &limits(96)));
        assert!(!signature_count_fits(97, &limits(97)));
        assert!(signature_count_fits(95, &limits(95)));
        assert!(!signature_count_fits(96, &limits(95)));
    }

    #[test]
    fn graph_consumption_suppresses_an_unusual_member_change_candidate() {
        let output = internal_change(1_001);
        assert!(terminal_transparent_change_index_unusual(&output, false));
        assert!(!terminal_transparent_change_index_unusual(&output, true));
    }
}

#[cfg(test)]
mod ownership_tests {
    use super::*;
    use vault_protocol::{NetworkId, RequestId, logical_manifest::LogicalManifestRound};
    #[test]
    fn future_round_parents_require_current_verified_ownership() {
        use crate::spend::OutputRole;
        use crate::{
            transparent_inputs::ReviewedTransparentOutput,
            transparent_inputs::TransparentOutputClassification,
        };
        use crate::{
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

#[cfg(test)]
mod mapping_tests {
    use super::*;
    #[test]
    fn signing_round_preserves_resource_classification() {
        for error in [
            SpendError::ResourceBytes("bounded test".into()),
            SpendError::ResourceCollections,
            SpendError::ResourceActions,
            SpendError::ResourceSignatures,
            SpendError::ResourceReviewItems,
            SpendError::ResourceReviewBytes,
            SpendError::ResourceAddress,
        ] {
            assert_eq!(
                map_member_prepare_error(MemberError::Spend(error)),
                SigningRoundPrepareError::ResourceLimit
            );
        }
        for error in [
            PrefixError::EncodingBound,
            PrefixError::GrowthOverflow,
            PrefixError::Graph(GraphCheckError::GrowthOverflow),
        ] {
            assert_eq!(
                map_prefix_prepare_error(error),
                SigningRoundPrepareError::ResourceLimit
            );
        }
    }
}
