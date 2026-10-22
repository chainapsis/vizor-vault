//! Privileged operation ownership for direct native custody adapters.
//!
//! This module does not authenticate the user. The mobile owner checks its
//! original deadline and native lifecycle, and a trusted platform adapter must
//! obtain the borrowed bytes through the approved protected key-access operation.
//! Neither this surface nor its lease is exposed through the Dart JSON bridge.

#[cfg(feature = "native-vault")]
use std::{collections::BTreeSet, sync::Arc};

#[cfg(feature = "native-vault")]
use seal_protocol::signing_round::{
    AcceptedPrefixDigest, SigningRoundRequest, SigningRoundResponse, SigningRoundResponseItem,
};
use seal_protocol::{
    LinkedTexResponse, OperationDigest, ReviewHash, SigningResponse, TransparentOperationResponse,
};
use zeroize::Zeroize;
#[cfg(feature = "native-vault")]
use zeroize::Zeroizing;

use crate::independent_batch::{
    ValidatedIndependentBatchRequest, sign_independent_batch_authorized,
};
use crate::independent_spend_bundle::{
    ValidatedIndependentSpendBundle, sign_independent_spend_bundle_with_context,
};
use crate::linked_tex::{ValidatedLinkedTexRequest, sign_linked_tex_authorized};
use crate::multiple_recipient::{
    ValidatedMultipleRecipientRequest, sign_multiple_recipient_authorized,
};
use crate::spend_v2::{ValidatedSpendV2, sign_spend_v2};
use crate::transparent_operation::{ValidatedTransparentOperation, sign_transparent_operation};
use crate::{AuthorizedRequest, ValidatedRequest, sign_authorized};
#[cfg(feature = "native-vault")]
use crate::{
    native_vault::{
        FreshVaultSigningContext, VaultProcessViewingIdentity, VaultViewingIdentityBinding,
    },
    signing_member::MemberError,
    spend_v2::SpendPolicyV2,
};

#[derive(Clone, Copy)]
pub struct ReviewBinding {
    request_digest: [u8; 32],
    review_hash: [u8; 32],
    effect_hash: [u8; 32],
}

impl ReviewBinding {
    pub const fn from_bytes(
        request_digest: [u8; 32],
        review_hash: [u8; 32],
        effect_hash: [u8; 32],
    ) -> Self {
        Self {
            request_digest,
            review_hash,
            effect_hash,
        }
    }

    fn matches_ordinary(&self, validated: &ValidatedRequest) -> bool {
        self.request_digest == *validated.request_digest().as_bytes()
            && self.review_hash == *validated.review_hash().as_bytes()
            && self.effect_hash == *validated.effect_hash()
    }

    fn matches_multiple(&self, validated: &ValidatedMultipleRecipientRequest) -> bool {
        self.request_digest == *validated.request_digest().as_bytes()
            && self.review_hash == *validated.review_hash().as_bytes()
            && self.effect_hash == *validated.effect_hash()
    }
}

#[derive(Clone, Copy)]
pub struct IndependentBatchReviewBinding {
    batch_digest: [u8; 32],
    review_hash: [u8; 32],
}

impl IndependentBatchReviewBinding {
    pub const fn from_bytes(batch_digest: [u8; 32], review_hash: [u8; 32]) -> Self {
        Self {
            batch_digest,
            review_hash,
        }
    }

    fn matches(&self, validated: &ValidatedIndependentBatchRequest) -> bool {
        self.batch_digest == *validated.batch_digest().as_bytes()
            && self.review_hash == *validated.review_hash()
    }
}

#[derive(Clone, Copy)]
pub struct LinkedTexReviewBinding {
    linked_digest: [u8; 32],
    review_hash: [u8; 32],
}

impl LinkedTexReviewBinding {
    pub const fn from_bytes(linked_digest: [u8; 32], review_hash: [u8; 32]) -> Self {
        Self {
            linked_digest,
            review_hash,
        }
    }

    fn matches(&self, validated: &ValidatedLinkedTexRequest) -> bool {
        self.linked_digest == *validated.linked_digest().as_bytes()
            && self.review_hash == *validated.review_hash()
    }
}

#[derive(Clone, Copy)]
pub struct TransparentOperationReviewBinding {
    operation_digest: OperationDigest,
    review_hash: ReviewHash,
}

impl TransparentOperationReviewBinding {
    pub const fn from_bytes(operation_digest: [u8; 32], review_hash: [u8; 32]) -> Self {
        Self {
            operation_digest: OperationDigest(operation_digest),
            review_hash: ReviewHash::new(review_hash),
        }
    }

    fn matches(&self, validated: &ValidatedTransparentOperation) -> bool {
        self.operation_digest == validated.operation_digest()
            && self.review_hash == validated.review_hash()
    }
}

struct NativeLease([u8; 32]);

impl Drop for NativeLease {
    fn drop(&mut self) {
        self.0.zeroize();
    }
}

/// An immutable native operation. Raw seed completion is crate-private;
/// native callers complete through the validated vault profile.
///
/// ```compile_fail
/// fn cannot_supply_raw_seed(operation: seal_core::native_operation::NativeOperation,
///                           lease: &[u8; 32], bytes: &[u8]) {
///     let _result = operation.finish(lease, bytes);
/// }
/// ```
pub struct NativeOperation {
    request: NativeRequest,
    lease: NativeLease,
}

/// A separate one-use owner for the complete independent-transaction batch.
/// It cannot be routed through the ordinary or multiple-recipient finish API.
///
/// ```compile_fail
/// fn cannot_reuse(
///     vault: &seal_core::native_vault::VaultMaterial,
///     operation: seal_core::native_operation::NativeIndependentBatchOperation,
///     lease: &[u8; 32],
/// ) {
///     let _first = vault.finish_independent_batch(operation, lease);
///     let _second = vault.finish_independent_batch(operation, lease);
/// }
/// ```
pub struct NativeIndependentBatchOperation {
    request: ValidatedIndependentBatchRequest,
    lease: NativeLease,
}

/// A one-use authority for a finite kind-17 independent schema-2 bundle.
/// It cannot expose or partially complete child signing operations. Dropping
/// it is the core cancellation boundary and clears the random lease.
///
/// ```compile_fail
/// fn cannot_reuse(
///     vault: &seal_core::native_vault::VaultMaterial,
///     operation: seal_core::native_operation::NativeIndependentSpendBundleOperation,
///     lease: &[u8; 32],
/// ) {
///     let _first = vault.finish_independent_spend_bundle(operation, lease);
///     let _second = vault.finish_independent_spend_bundle(operation, lease);
/// }
/// ```
pub struct NativeIndependentSpendBundleOperation {
    request: ValidatedIndependentSpendBundle,
    lease: NativeLease,
}

/// A separate one-use owner for the complete linked TEX pair.
pub struct NativeLinkedTexOperation {
    request: ValidatedLinkedTexRequest,
    lease: NativeLease,
}

/// A separate one-use owner for one general transparent operation.
pub struct NativeTransparentOperation {
    request: ValidatedTransparentOperation,
    lease: NativeLease,
}

/// A one-use native owner for the versioned shared spend contract.
///
/// The binding includes the shielded sighash in addition to the effects and
/// review hash. Raw PCZT signing is not exposed by this operation.
#[allow(dead_code)] // Root owns the platform adapter seam that constructs and finishes this.
pub struct NativeSpendOperation {
    request: ValidatedSpendV2,
    lease: NativeLease,
}

#[derive(Clone, Copy)]
pub struct SpendReviewBinding {
    request_id: [u8; 32],
    request_digest: [u8; 32],
    review_hash: [u8; 32],
    effect_hash: [u8; 32],
    shielded_sighash: [u8; 32],
}

#[derive(Clone, Copy)]
pub struct IndependentSpendBundleReviewBinding {
    bundle_id: [u8; 32],
    network: seal_protocol::NetworkId,
    account_commitment: [u8; 32],
    bundle_digest: [u8; 32],
    review_hash: [u8; 32],
}

impl IndependentSpendBundleReviewBinding {
    pub const fn from_bytes(
        bundle_id: [u8; 32],
        network: seal_protocol::NetworkId,
        account_commitment: [u8; 32],
        bundle_digest: [u8; 32],
        review_hash: [u8; 32],
    ) -> Self {
        Self {
            bundle_id,
            network,
            account_commitment,
            bundle_digest,
            review_hash,
        }
    }

    fn matches(&self, validated: &ValidatedIndependentSpendBundle) -> bool {
        self.bundle_id == validated.request().bundle_id.0
            && self.network == validated.request().network
            && self.account_commitment == *validated.request().account_commitment.as_bytes()
            && self.bundle_digest == validated.request().bundle_digest.0
            && self.review_hash == *validated.review_hash().as_bytes()
    }
}

impl SpendReviewBinding {
    pub const fn from_bytes(
        request_id: [u8; 32],
        request_digest: [u8; 32],
        review_hash: [u8; 32],
        effect_hash: [u8; 32],
        shielded_sighash: [u8; 32],
    ) -> Self {
        Self {
            request_id,
            request_digest,
            review_hash,
            effect_hash,
            shielded_sighash,
        }
    }

    fn matches(&self, validated: &ValidatedSpendV2) -> bool {
        self.request_id == *validated.request_id().as_bytes()
            && self.request_digest == *validated.request_digest().as_bytes()
            && self.review_hash == *validated.review_hash().as_bytes()
            && self.effect_hash == *validated.effect_hash()
            && self.shielded_sighash == *validated.shielded_sighash()
    }
}

enum NativeRequest {
    Ordinary(ValidatedRequest),
    MultipleRecipient(ValidatedMultipleRecipientRequest),
}

/// The exact reviewed request recovered from an approval that never entered
/// signing. The former authorization lease is consumed with the operation.
pub enum RecoveredNativeRequest {
    Ordinary(ValidatedRequest),
    MultipleRecipient(ValidatedMultipleRecipientRequest),
}

#[derive(Debug, PartialEq, Eq)]
pub enum BeginError {
    BindingMismatch,
    EntropyUnavailable,
}

#[derive(Debug, PartialEq, Eq)]
pub enum FinishError {
    LeaseMismatch,
    SigningFailed,
}

impl NativeOperation {
    /// Consumes the exact reviewed request, including on a binding failure.
    pub fn begin(validated: ValidatedRequest, observed: ReviewBinding) -> Result<Self, BeginError> {
        if !observed.matches_ordinary(&validated) {
            return Err(BeginError::BindingMismatch);
        }
        Self::begin_validated(NativeRequest::Ordinary(validated))
    }

    /// Begins only the bounded two-to-four recipient authority. It cannot
    /// reinterpret an ordinary validation result as the expanded profile.
    pub fn begin_multiple_recipient(
        validated: ValidatedMultipleRecipientRequest,
        observed: ReviewBinding,
    ) -> Result<Self, BeginError> {
        if !observed.matches_multiple(&validated) {
            return Err(BeginError::BindingMismatch);
        }
        Self::begin_validated(NativeRequest::MultipleRecipient(validated))
    }

    fn begin_validated(request: NativeRequest) -> Result<Self, BeginError> {
        let mut lease = NativeLease([0; 32]);
        for _ in 0..3 {
            getrandom::fill(&mut lease.0).map_err(|_| BeginError::EntropyUnavailable)?;
            if lease.0 != [0; 32] {
                return Ok(Self { request, lease });
            }
        }
        Err(BeginError::EntropyUnavailable)
    }

    pub fn lease_bytes(&self) -> &[u8; 32] {
        &self.lease.0
    }

    pub fn matches_lease(&self, candidate: &[u8; 32]) -> bool {
        self.lease.0 == *candidate
    }

    pub fn into_reviewed_request(self) -> RecoveredNativeRequest {
        match self.request {
            NativeRequest::Ordinary(request) => RecoveredNativeRequest::Ordinary(request),
            NativeRequest::MultipleRecipient(request) => {
                RecoveredNativeRequest::MultipleRecipient(request)
            }
        }
    }

    #[cfg(feature = "native-vault")]
    pub(crate) fn account_commitment(&self) -> seal_protocol::AccountCommitment {
        match &self.request {
            NativeRequest::Ordinary(validated) => validated.account_commitment,
            NativeRequest::MultipleRecipient(validated) => validated.account_commitment(),
        }
    }

    /// Consumes the operation on success, wrong bytes, or any signing error.
    /// The caller owns and clears the borrowed plaintext after this returns.
    pub(crate) fn finish(
        self,
        candidate: &[u8; 32],
        authenticated_bytes: &[u8],
    ) -> Result<SigningResponse, FinishError> {
        if !self.matches_lease(candidate) {
            return Err(FinishError::LeaseMismatch);
        }
        match self.request {
            NativeRequest::Ordinary(validated) => {
                sign_authorized(AuthorizedRequest { validated }, authenticated_bytes)
            }
            NativeRequest::MultipleRecipient(validated) => sign_multiple_recipient_authorized(
                validated.authorize_native(),
                authenticated_bytes,
            ),
        }
        .map_err(|_| FinishError::SigningFailed)
    }
}

impl NativeIndependentBatchOperation {
    /// Consumes the exact validated batch, including on a binding failure.
    pub fn begin(
        validated: ValidatedIndependentBatchRequest,
        observed: IndependentBatchReviewBinding,
    ) -> Result<Self, BeginError> {
        if !observed.matches(&validated) {
            return Err(BeginError::BindingMismatch);
        }
        let mut lease = NativeLease([0; 32]);
        for _ in 0..3 {
            getrandom::fill(&mut lease.0).map_err(|_| BeginError::EntropyUnavailable)?;
            if lease.0 != [0; 32] {
                return Ok(Self {
                    request: validated,
                    lease,
                });
            }
        }
        Err(BeginError::EntropyUnavailable)
    }

    pub fn lease_bytes(&self) -> &[u8; 32] {
        &self.lease.0
    }

    pub fn matches_lease(&self, candidate: &[u8; 32]) -> bool {
        self.lease.0 == *candidate
    }

    pub fn into_reviewed_request(self) -> ValidatedIndependentBatchRequest {
        self.request
    }

    #[cfg(feature = "native-vault")]
    pub(crate) fn account_commitment(&self) -> seal_protocol::AccountCommitment {
        self.request.account_commitment()
    }

    /// Consumes the whole operation on success, wrong bytes, or signing error.
    pub(crate) fn finish(
        self,
        candidate: &[u8; 32],
        authenticated_bytes: &[u8],
    ) -> Result<seal_protocol::IndependentBatchResponse, FinishError> {
        if !self.matches_lease(candidate) {
            return Err(FinishError::LeaseMismatch);
        }
        sign_independent_batch_authorized(self.request.authorize_native(), authenticated_bytes)
            .map_err(|_| FinishError::SigningFailed)
    }
}

impl NativeIndependentSpendBundleOperation {
    /// Consumes the complete validated bundle even when the observed binding
    /// is stale or substituted.
    pub fn begin(
        validated: ValidatedIndependentSpendBundle,
        observed: IndependentSpendBundleReviewBinding,
    ) -> Result<Self, BeginError> {
        if !observed.matches(&validated) {
            return Err(BeginError::BindingMismatch);
        }
        let mut lease = NativeLease([0; 32]);
        for _ in 0..3 {
            getrandom::fill(&mut lease.0).map_err(|_| BeginError::EntropyUnavailable)?;
            if lease.0 != [0; 32] {
                return Ok(Self {
                    request: validated,
                    lease,
                });
            }
        }
        Err(BeginError::EntropyUnavailable)
    }

    pub fn lease_bytes(&self) -> &[u8; 32] {
        &self.lease.0
    }

    pub fn matches_lease(&self, candidate: &[u8; 32]) -> bool {
        self.lease.0 == *candidate
    }

    pub fn into_reviewed_request(self) -> ValidatedIndependentSpendBundle {
        self.request
    }

    /// Consumes the entire operation on every terminal outcome.
    pub(crate) fn finish_with_context(
        self,
        candidate: &[u8; 32],
        context: FreshVaultSigningContext,
    ) -> Result<seal_protocol::independent_spend_bundle::IndependentSpendBundleResponse, FinishError>
    {
        if !self.matches_lease(candidate) {
            return Err(FinishError::LeaseMismatch);
        }
        sign_independent_spend_bundle_with_context(self.request, context)
            .map_err(|_| FinishError::SigningFailed)
    }

    #[cfg(test)]
    pub(crate) fn finish(
        self,
        candidate: &[u8; 32],
        seed: &[u8],
    ) -> Result<seal_protocol::independent_spend_bundle::IndependentSpendBundleResponse, FinishError>
    {
        let network = self.request.request().network;
        let context = FreshVaultSigningContext::from_fixture_seed(network, seed)
            .map_err(|_| FinishError::SigningFailed)?;
        self.finish_with_context(candidate, context)
    }
}

impl NativeLinkedTexOperation {
    /// Consumes the exact validated pair, including on a binding failure.
    pub fn begin(
        validated: ValidatedLinkedTexRequest,
        observed: LinkedTexReviewBinding,
    ) -> Result<Self, BeginError> {
        if !observed.matches(&validated) {
            return Err(BeginError::BindingMismatch);
        }
        let mut lease = NativeLease([0; 32]);
        for _ in 0..3 {
            getrandom::fill(&mut lease.0).map_err(|_| BeginError::EntropyUnavailable)?;
            if lease.0 != [0; 32] {
                return Ok(Self {
                    request: validated,
                    lease,
                });
            }
        }
        Err(BeginError::EntropyUnavailable)
    }

    pub fn lease_bytes(&self) -> &[u8; 32] {
        &self.lease.0
    }

    pub fn matches_lease(&self, candidate: &[u8; 32]) -> bool {
        self.lease.0 == *candidate
    }

    pub fn into_reviewed_request(self) -> ValidatedLinkedTexRequest {
        self.request
    }

    #[cfg(feature = "native-vault")]
    pub(crate) fn account_commitment(&self) -> seal_protocol::AccountCommitment {
        self.request.account_commitment()
    }

    /// Consumes the complete pair on success, wrong bytes, or signing error.
    pub(crate) fn finish(
        self,
        candidate: &[u8; 32],
        authenticated_bytes: &[u8],
    ) -> Result<LinkedTexResponse, FinishError> {
        if !self.matches_lease(candidate) {
            return Err(FinishError::LeaseMismatch);
        }
        sign_linked_tex_authorized(self.request.authorize_native(), authenticated_bytes)
            .map_err(|_| FinishError::SigningFailed)
    }
}

impl NativeTransparentOperation {
    /// Consumes the exact validated operation, including on binding failure.
    pub fn begin(
        validated: ValidatedTransparentOperation,
        observed: TransparentOperationReviewBinding,
    ) -> Result<Self, BeginError> {
        if !observed.matches(&validated) {
            return Err(BeginError::BindingMismatch);
        }
        let mut lease = NativeLease([0; 32]);
        for _ in 0..3 {
            getrandom::fill(&mut lease.0).map_err(|_| BeginError::EntropyUnavailable)?;
            if lease.0 != [0; 32] {
                return Ok(Self {
                    request: validated,
                    lease,
                });
            }
        }
        Err(BeginError::EntropyUnavailable)
    }

    pub fn lease_bytes(&self) -> &[u8; 32] {
        &self.lease.0
    }

    pub fn matches_lease(&self, candidate: &[u8; 32]) -> bool {
        self.lease.0 == *candidate
    }

    pub fn into_reviewed_request(self) -> ValidatedTransparentOperation {
        self.request
    }

    #[cfg(feature = "native-vault")]
    pub(crate) fn account_commitment(&self) -> seal_protocol::AccountCommitment {
        self.request.account_commitment()
    }

    /// Consumes the complete operation on every terminal result.
    pub(crate) fn finish(
        self,
        candidate: &[u8; 32],
        authenticated_bytes: &[u8],
    ) -> Result<TransparentOperationResponse, FinishError> {
        if !self.matches_lease(candidate) {
            return Err(FinishError::LeaseMismatch);
        }
        sign_transparent_operation(self.request.authorize_native(), authenticated_bytes)
            .map_err(|_| FinishError::SigningFailed)
    }
}

#[allow(dead_code)] // Root owns the platform adapter seam that calls the crate-private methods.
impl NativeSpendOperation {
    /// Consumes the exact validated spend even when the observed review binding
    /// is stale or substituted.
    pub fn begin(
        validated: ValidatedSpendV2,
        observed: SpendReviewBinding,
    ) -> Result<Self, BeginError> {
        if !observed.matches(&validated) {
            return Err(BeginError::BindingMismatch);
        }
        let mut lease = NativeLease([0; 32]);
        for _ in 0..3 {
            getrandom::fill(&mut lease.0).map_err(|_| BeginError::EntropyUnavailable)?;
            if lease.0 != [0; 32] {
                return Ok(Self {
                    request: validated,
                    lease,
                });
            }
        }
        Err(BeginError::EntropyUnavailable)
    }

    pub fn lease_bytes(&self) -> &[u8; 32] {
        &self.lease.0
    }

    pub fn matches_lease(&self, candidate: &[u8; 32]) -> bool {
        self.lease.0 == *candidate
    }

    pub fn into_reviewed_request(self) -> ValidatedSpendV2 {
        self.request
    }

    #[cfg(feature = "native-vault")]
    pub(crate) fn account_commitment(&self) -> seal_protocol::AccountCommitment {
        self.request.account_commitment()
    }

    /// Consumes the operation for every terminal outcome. Platform custody owns
    /// the borrowed secret lifetime and must clear it after this returns.
    pub(crate) fn finish(
        self,
        candidate: &[u8; 32],
        authenticated_bytes: &[u8],
    ) -> Result<SigningResponse, FinishError> {
        if !self.matches_lease(candidate) {
            return Err(FinishError::LeaseMismatch);
        }
        sign_spend_v2(self.request.authorize_native(), authenticated_bytes)
            .map_err(|_| FinishError::SigningFailed)
    }
}

#[cfg(feature = "native-vault")]
use crate::signing_round_verification::{
    PreparedRoundState, RoundPrefixState, SigningMemberReview, SigningRoundLimits,
    compute_candidate_review, pool_from_review, prepare_round,
};
#[cfg(feature = "native-vault")]
pub use crate::signing_round_verification::{
    SigningRoundLimitError, SigningRoundPoolReview, SigningRoundPrepareError,
    SigningRoundProjectionError, SigningRoundResponseProjection, SigningRoundReview,
    SigningRoundReviewBinding, SigningRoundVerifiedIntermediate,
};
#[cfg(all(test, feature = "native-vault"))]
use crate::signing_round_verification::{
    map_member_prepare_error, map_prefix_prepare_error, member_resource_bytes,
    reject_unproven_future_transparent_parents, skip_next_prepare_future_parent_guard_for_test,
};

#[cfg(feature = "native-vault")]
pub type NativeSigningRoundLimits = SigningRoundLimits;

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
    state: Arc<RoundPrefixState>,
}

#[cfg(feature = "native-vault")]
impl ComputedSigningPrefix {
    pub fn digest(&self) -> [u8; 32] {
        self.state.inner.digest()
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
    state: PreparedRoundState,
    identity: VaultViewingIdentityBinding,
    prior: Option<Arc<ComputedSigningPrefix>>,
}

#[cfg(feature = "native-vault")]
impl PreparedSigningRound {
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
    pub fn member_reviews_with_hashes(
        &self,
    ) -> impl ExactSizeIterator<Item = (u32, SigningMemberReview<'_>, ReviewHash)> + '_ {
        self.state
            .members
            .iter()
            .zip(self.state.request.children())
            .map(|(member, child)| {
                (
                    child.global_ordinal(),
                    member.review(),
                    *member.review_hash(),
                )
            })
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
            &u32::try_from(self.state.members.len())
                .map_err(|_| SigningRoundProjectionError::ResourceLimit)?
                .to_be_bytes(),
        );
        for (member, child) in self.state.members.iter().zip(self.state.request.children()) {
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
            if next > self.state.limits.max_review_bytes {
                return Err(SigningRoundProjectionError::ResourceLimit);
            }
            encoded
                .try_reserve_exact(
                    9usize
                        .checked_add(review.len())
                        .ok_or(SigningRoundProjectionError::ResourceLimit)?,
                )
                .map_err(|_| SigningRoundProjectionError::ResourceLimit)?;
            encoded.extend_from_slice(&child.global_ordinal().to_be_bytes());
            encoded.push(match member.purpose() {
                crate::signing_round_verification::SigningPurpose::Payment => 0,
                crate::signing_round_verification::SigningPurpose::VotingDelegation => 1,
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
        if observed != self.state.review.binding {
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
///     operation: seal_core::native_operation::NativeSigningRoundOperation,
///     lease: &[u8; 32],
///     identity: &seal_core::native_vault::VaultProcessViewingIdentity,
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
        } = self.prepared;
        let PreparedRoundState {
            request,
            members,
            candidate: prepared_candidate,
            prior,
            review: prepared_review,
            limits,
        } = state;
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
                member
                    .revalidate(context.identity().transparent_operation(), &context)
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
            let manifest = match &prior {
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
                prior.as_deref().map(|prefix| &prefix.inner),
                &refs,
                &limits,
            )
            .map_err(map_aggregate_finish_error)?;
            (candidate, review)
        };
        if candidate.canonical_cbor() != prepared_candidate.canonical_cbor()
            || review.binding != prepared_review.binding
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
        for member in &fresh {
            member.collect_transparent_children(&mut transparent_children);
        }
        let signing_keys = context
            .prepare_signing_keys(transparent_children)
            .map_err(|_| SigningRoundFinishError::Revalidation)?;
        let mut items = Vec::new();
        items
            .try_reserve_exact(fresh.len())
            .map_err(|_| SigningRoundFinishError::ResourceLimit)?;
        for ((ordinal, expected), member) in expected.into_iter().zip(fresh) {
            let signed = member.sign(&signing_keys).map_err(|error| {
                map_member_finish_error(error, SigningRoundFinishError::Signing)
            })?;
            items.push(SigningRoundResponseItem::new(
                ordinal,
                SigningResponse {
                    request_id: signed.request_id,
                    account_commitment: signed.account_commitment,
                    request_digest: signed.request_digest,
                    review_hash: signed.review_hash,
                    signatures: signed.signatures,
                },
            ));
            let actual = &items
                .last()
                .expect("just pushed response item")
                .response()
                .signatures;
            if actual.len() != expected.len()
                || actual
                    .iter()
                    .zip(&expected)
                    .any(|(actual, expected)| (actual.pool, actual.action_index) != *expected)
            {
                return Err(SigningRoundFinishError::BindingMismatch);
            }
        }
        let typed_response = SigningRoundResponse::new(
            &request,
            ReviewHash::new(review.binding.0),
            AcceptedPrefixDigest::new(candidate.digest()),
            items,
        )
        .map_err(|_| SigningRoundFinishError::Protocol)?;
        let canonical_response = typed_response
            .encode_sensitive()
            .map_err(|_| SigningRoundFinishError::Protocol)?;
        let manifest = match prior {
            Some(prefix) => Arc::clone(&prefix.manifest),
            None => Arc::new(
                request
                    .into_round_zero_manifest()
                    .map_err(|_| SigningRoundFinishError::BindingMismatch)?,
            ),
        };
        Ok(CompletedSigningRound {
            typed_response,
            canonical_response,
            candidate: ComputedSigningPrefix {
                state: Arc::new(RoundPrefixState {
                    inner: candidate,
                    manifest,
                }),
            },
        })
    }
}

#[cfg(all(test, feature = "native-vault"))]
impl NativeSigningRoundOperation {
    pub(crate) fn finish(
        self,
        candidate_lease: &[u8; 32],
        fresh_identity: &VaultProcessViewingIdentity,
        seed: &[u8],
    ) -> Result<CompletedSigningRound, SigningRoundFinishError> {
        if self.prepared.identity != fresh_identity.binding() {
            return Err(SigningRoundFinishError::IdentityMismatch);
        }
        let context = FreshVaultSigningContext::from_fixture_seed(
            fresh_identity.legacy_account().network(),
            seed,
        )
        .map_err(|_| SigningRoundFinishError::Revalidation)?;
        if !fresh_identity.matches(context.identity()) {
            return Err(SigningRoundFinishError::Revalidation);
        }
        self.finish_with_context(candidate_lease, context)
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
///     completed: seal_core::native_operation::CompletedSigningRound,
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
}

#[cfg(feature = "native-vault")]
pub(crate) fn prepare_signing_round_zero(
    identity: &VaultProcessViewingIdentity,
    policy: SpendPolicyV2,
    request: SigningRoundRequest,
    limits: NativeSigningRoundLimits,
) -> Result<PreparedSigningRound, SigningRoundPrepareError> {
    let state = prepare_round(
        identity.transparent_operation(),
        policy,
        request,
        None,
        limits,
    )?;
    Ok(PreparedSigningRound {
        state,
        identity: identity.binding(),
        prior: None,
    })
}

#[cfg(feature = "native-vault")]
pub(crate) fn prepare_signing_round_continuation(
    identity: &VaultProcessViewingIdentity,
    policy: SpendPolicyV2,
    request: SigningRoundRequest,
    prior: Arc<ComputedSigningPrefix>,
    limits: NativeSigningRoundLimits,
) -> Result<PreparedSigningRound, SigningRoundPrepareError> {
    let state = prepare_round(
        identity.transparent_operation(),
        policy,
        request,
        Some(Arc::clone(&prior.state)),
        limits,
    )?;
    Ok(PreparedSigningRound {
        state,
        identity: identity.binding(),
        prior: Some(prior),
    })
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
    use crate::independent_batch::{IndependentBatchPolicy, validate_independent_batch_request};
    use crate::multiple_recipient::{
        MultipleRecipientPolicy, validate_multiple_recipient_signing_request,
    };
    use crate::native_vault::process_viewing_identity_from_raw_seed_for_test;
    use crate::spend_v2::{SpendError, SpendPolicyV2, SpendScopeV2, validate_spend_v2};
    use crate::spend_v2::{bundle_sign_observer, reset_bundle_sign_observer};
    use crate::verified_graph::tests::load_fixture;
    use crate::verified_graph::{GraphCheckError, prefix::PrefixError};
    use crate::{AccountContext, Policy, validate_signing_request};
    use seal_protocol::{
        Message, NetworkId, RequestId, SigningRequest,
        logical_manifest::{LogicalManifestRound, LogicalOperationId, LogicalSigningManifest},
        signing_round::{AcceptedPrefixDigest, SigningRoundRequest, SigningRoundRequestChild},
    };

    fn reviewed() -> ValidatedRequest {
        let Message::AccountExport(account) = Message::decode(include_bytes!(
            "../../../fixtures/ordinary-send/account-export.cbor"
        ))
        .unwrap() else {
            panic!("account fixture");
        };
        let Message::SigningRequest(request) = Message::decode(include_bytes!(
            "../../../fixtures/ordinary-send/request.cbor"
        ))
        .unwrap() else {
            panic!("request fixture");
        };
        let context = AccountContext::from_ufvk(
            account.network,
            &account.canonical_ufvk,
            account.account_commitment,
        )
        .unwrap();
        validate_signing_request(Policy::nu6_3(NetworkId::Testnet), &request, &context).unwrap()
    }

    fn binding(request: &ValidatedRequest) -> ReviewBinding {
        ReviewBinding::from_bytes(
            *request.request_digest().as_bytes(),
            *request.review_hash().as_bytes(),
            *request.effect_hash(),
        )
    }

    fn reviewed_spend() -> crate::spend_v2::ValidatedSpendV2 {
        let bytes = std::fs::read(
            std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../../fixtures/producer-contract/v6-both-input-pools/signer.pczt"),
        )
        .unwrap();
        let seed = [0; 32];
        let account = AccountContext::from_synthetic_seed(NetworkId::Testnet, &seed).unwrap();
        let request = SigningRequest::new(
            RequestId::new([0x61; 32]),
            NetworkId::Testnet,
            account.account_commitment(),
            bytes,
        )
        .unwrap();
        validate_spend_v2(
            SpendPolicyV2::provisional(NetworkId::Testnet),
            &request,
            &account,
            SpendScopeV2::Single,
        )
        .unwrap()
    }

    fn spend_binding(request: &crate::spend_v2::ValidatedSpendV2) -> SpendReviewBinding {
        SpendReviewBinding::from_bytes(
            *request.request_id().as_bytes(),
            *request.request_digest().as_bytes(),
            *request.review_hash().as_bytes(),
            *request.effect_hash(),
            *request.shielded_sighash(),
        )
    }

    fn reviewed_multiple() -> ValidatedMultipleRecipientRequest {
        let Message::AccountExport(account) = Message::decode(include_bytes!(
            "../../../fixtures/multiple-recipient/account-export.cbor"
        ))
        .unwrap() else {
            panic!("account fixture");
        };
        let Message::SigningRequest(request) = Message::decode(include_bytes!(
            "../../../fixtures/multiple-recipient/request.cbor"
        ))
        .unwrap() else {
            panic!("request fixture");
        };
        let context = AccountContext::from_ufvk(
            account.network,
            &account.canonical_ufvk,
            account.account_commitment,
        )
        .unwrap();
        validate_multiple_recipient_signing_request(
            MultipleRecipientPolicy::bounded(NetworkId::Testnet),
            &request,
            &context,
        )
        .unwrap()
    }

    fn multiple_binding(request: &ValidatedMultipleRecipientRequest) -> ReviewBinding {
        ReviewBinding::from_bytes(
            *request.request_digest().as_bytes(),
            *request.review_hash().as_bytes(),
            *request.effect_hash(),
        )
    }

    fn round_limits() -> NativeSigningRoundLimits {
        NativeSigningRoundLimits::new(64, 4096, 64, 8 * 1024 * 1024, 8 * 1024 * 1024, 64).unwrap()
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
        let policy = SpendPolicyV2::provisional(NetworkId::Testnet);
        let native = identity
            .prepare_signing_round_zero(policy, request.clone(), round_limits())
            .unwrap();
        let pure = crate::signing_round_verification::prepare_round_zero(
            identity.transparent_operation(),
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
        let policy = SpendPolicyV2::provisional(NetworkId::Testnet);
        let first_request = request_for_round(&fixture, &manifest, 0, None);
        let native_prepared = identity
            .prepare_signing_round_zero(policy, first_request.clone(), round_limits())
            .unwrap();
        let pure_prepared = crate::signing_round_verification::prepare_round_zero(
            identity.transparent_operation(),
            policy,
            first_request.clone(),
            round_limits(),
        )
        .unwrap();
        let binding = native_prepared.review().binding();
        let operation = native_prepared.approve(binding).unwrap();
        let lease = *operation.lease_bytes();
        let completed = operation.finish(&lease, &identity, &[0; 32]).unwrap();
        let pure_verified = pure_prepared
            .verify_response(completed.canonical_response())
            .unwrap();
        let (_, native_prefix) = completed.into_publication_parts();
        assert_eq!(native_prefix.digest(), pure_verified.prefix().digest());
        let pure_prefix = Arc::new(pure_verified.into_parts().1);
        let native_prefix = Arc::new(native_prefix);

        let alternate_prepared = identity
            .prepare_signing_round_zero(policy, first_request, round_limits())
            .unwrap();
        let alternate_binding = alternate_prepared.review().binding();
        let alternate_operation = alternate_prepared.approve(alternate_binding).unwrap();
        let alternate_lease = *alternate_operation.lease_bytes();
        let alternate_completed = alternate_operation
            .finish(&alternate_lease, &identity, &[0; 32])
            .unwrap();
        let (_, alternate_prefix) = alternate_completed.into_publication_parts();
        let alternate_prefix = Arc::new(alternate_prefix);

        let second = request_for_round(&fixture, &manifest, 1, Some(&native_prefix));
        let mut mismatched = identity
            .prepare_signing_round_continuation(
                policy,
                second.clone(),
                Arc::clone(&native_prefix),
                round_limits(),
            )
            .unwrap();
        mismatched.prior = Some(alternate_prefix);
        let mismatched_binding = mismatched.review().binding();
        let mismatched_operation = mismatched.approve(mismatched_binding).unwrap();
        let mismatched_lease = *mismatched_operation.lease_bytes();
        reset_bundle_sign_observer();
        assert!(matches!(
            mismatched_operation.finish(&mismatched_lease, &identity, &[0; 32]),
            Err(SigningRoundFinishError::BindingMismatch)
        ));
        assert_eq!(bundle_sign_observer(), 0);

        let mut missing = identity
            .prepare_signing_round_continuation(
                policy,
                second.clone(),
                Arc::clone(&native_prefix),
                round_limits(),
            )
            .unwrap();
        missing.prior = None;
        let missing_binding = missing.review().binding();
        let missing_operation = missing.approve(missing_binding).unwrap();
        let missing_lease = *missing_operation.lease_bytes();
        reset_bundle_sign_observer();
        assert!(matches!(
            missing_operation.finish(&missing_lease, &identity, &[0; 32]),
            Err(SigningRoundFinishError::BindingMismatch)
        ));
        assert_eq!(bundle_sign_observer(), 0);

        let native = identity
            .prepare_signing_round_continuation(
                policy,
                second.clone(),
                Arc::clone(&native_prefix),
                round_limits(),
            )
            .unwrap();
        let pure = crate::signing_round_verification::prepare_round_continuation(
            identity.transparent_operation(),
            policy,
            second,
            pure_prefix,
            round_limits(),
        )
        .unwrap();
        assert_shared_prepared_equivalent(&native, &pure);
    }

    fn reviewed_independent_batch() -> ValidatedIndependentBatchRequest {
        let Message::AccountExport(account) = Message::decode(include_bytes!(
            "../../../fixtures/independent-batch/account-export.cbor"
        ))
        .unwrap() else {
            panic!("batch account fixture");
        };
        let Message::IndependentBatchRequest(request) = Message::decode(include_bytes!(
            "../../../fixtures/independent-batch/request.cbor"
        ))
        .unwrap() else {
            panic!("batch request fixture");
        };
        let context = AccountContext::from_ufvk(
            account.network,
            &account.canonical_ufvk,
            account.account_commitment,
        )
        .unwrap();
        validate_independent_batch_request(
            IndependentBatchPolicy::bounded(NetworkId::Testnet),
            &request,
            &context,
        )
        .unwrap()
    }

    fn independent_batch_binding(
        request: &ValidatedIndependentBatchRequest,
    ) -> IndependentBatchReviewBinding {
        IndependentBatchReviewBinding::from_bytes(
            *request.batch_digest().as_bytes(),
            *request.review_hash(),
        )
    }

    #[test]
    fn each_observed_binding_is_checked_against_the_owned_request() {
        for field in 0..3 {
            let request = reviewed();
            let mut observed = binding(&request);
            match field {
                0 => observed.request_digest[0] ^= 1,
                1 => observed.review_hash[0] ^= 1,
                _ => observed.effect_hash[0] ^= 1,
            }
            assert!(matches!(
                NativeOperation::begin(request, observed),
                Err(BeginError::BindingMismatch)
            ));
        }
    }

    #[test]
    fn a_fresh_nonzero_lease_consumes_the_real_signing_operation() {
        let request = reviewed();
        let expected_digest = *request.request_digest();
        let observed = binding(&request);
        let operation = NativeOperation::begin(request, observed).unwrap();
        let lease = *operation.lease_bytes();
        assert_ne!(lease, [0; 32]);
        let other_request = reviewed();
        let other_binding = binding(&other_request);
        let other = NativeOperation::begin(other_request, other_binding).unwrap();
        assert_ne!(lease, *other.lease_bytes());
        let response = operation.finish(&lease, &[0x53; 32]).unwrap();
        assert_eq!(response.request_digest, expected_digest);
        assert!(!response.signatures.is_empty());
    }

    #[test]
    fn wrong_lease_and_wrong_account_bytes_fail_terminally() {
        let request = reviewed();
        let observed = binding(&request);
        let operation = NativeOperation::begin(request, observed).unwrap();
        let mut lease = *operation.lease_bytes();
        lease[0] ^= 1;
        assert!(matches!(
            operation.finish(&lease, &[0x53; 32]),
            Err(FinishError::LeaseMismatch)
        ));
        let request = reviewed();
        let observed = binding(&request);
        let operation = NativeOperation::begin(request, observed).unwrap();
        let lease = *operation.lease_bytes();
        assert!(matches!(
            operation.finish(&lease, &[0x54; 32]),
            Err(FinishError::SigningFailed)
        ));
    }

    #[test]
    fn multiple_recipient_authority_is_bound_and_consumed_once() {
        let request = reviewed_multiple();
        let expected_digest = *request.request_digest();
        let observed = multiple_binding(&request);
        let operation = NativeOperation::begin_multiple_recipient(request, observed).unwrap();
        let lease = *operation.lease_bytes();
        let response = operation.finish(&lease, &[0x53; 32]).unwrap();
        assert_eq!(response.request_digest, expected_digest);
        assert_eq!(response.signatures.len(), 1);

        for field in 0..3 {
            let request = reviewed_multiple();
            let mut observed = multiple_binding(&request);
            match field {
                0 => observed.request_digest[0] ^= 1,
                1 => observed.review_hash[0] ^= 1,
                _ => observed.effect_hash[0] ^= 1,
            }
            assert!(matches!(
                NativeOperation::begin_multiple_recipient(request, observed),
                Err(BeginError::BindingMismatch)
            ));
        }
    }

    #[test]
    fn independent_batch_authority_is_bound_and_returns_only_the_complete_set() {
        let request = reviewed_independent_batch();
        let expected_digest = *request.batch_digest();
        let expected_count = request.request().items.len();
        let observed = independent_batch_binding(&request);
        let operation = NativeIndependentBatchOperation::begin(request, observed).unwrap();
        let lease = *operation.lease_bytes();
        let response = operation.finish(&lease, &[0x53; 32]).unwrap();
        assert_eq!(response.batch_digest, expected_digest);
        assert_eq!(response.items.len(), expected_count);

        for field in 0..2 {
            let request = reviewed_independent_batch();
            let mut observed = independent_batch_binding(&request);
            match field {
                0 => observed.batch_digest[0] ^= 1,
                _ => observed.review_hash[0] ^= 1,
            }
            assert!(matches!(
                NativeIndependentBatchOperation::begin(request, observed),
                Err(BeginError::BindingMismatch)
            ));
        }
    }

    #[test]
    fn independent_batch_wrong_lease_and_foreign_seed_fail_terminally() {
        let request = reviewed_independent_batch();
        let observed = independent_batch_binding(&request);
        let operation = NativeIndependentBatchOperation::begin(request, observed).unwrap();
        let mut lease = *operation.lease_bytes();
        lease[0] ^= 1;
        assert!(matches!(
            operation.finish(&lease, &[0x53; 32]),
            Err(FinishError::LeaseMismatch)
        ));

        let request = reviewed_independent_batch();
        let observed = independent_batch_binding(&request);
        let operation = NativeIndependentBatchOperation::begin(request, observed).unwrap();
        let lease = *operation.lease_bytes();
        assert!(matches!(
            operation.finish(&lease, &[0x54; 32]),
            Err(FinishError::SigningFailed)
        ));
    }

    #[test]
    fn shared_spend_operation_is_review_bound_and_single_use() {
        let request = reviewed_spend();
        let observed = spend_binding(&request);
        let operation = NativeSpendOperation::begin(request, observed).unwrap();
        let lease = *operation.lease_bytes();
        let response = operation.finish(&lease, &[0; 32]).unwrap();
        assert_eq!(response.signatures.len(), 3);

        let request = reviewed_spend();
        let mut observed = spend_binding(&request);
        observed.request_id[0] ^= 1;
        assert!(matches!(
            NativeSpendOperation::begin(request, observed),
            Err(BeginError::BindingMismatch)
        ));

        let request = reviewed_spend();
        let observed = spend_binding(&request);
        let operation = NativeSpendOperation::begin(request, observed).unwrap();
        let mut wrong_lease = *operation.lease_bytes();
        wrong_lease[0] ^= 1;
        assert!(matches!(
            operation.finish(&wrong_lease, &[0; 32]),
            Err(FinishError::LeaseMismatch)
        ));
    }

    #[test]
    fn signing_round_zero_prepares_reviews_and_completes_raw_sdk_fixture() {
        let (_fixture, request) = fixture_round("direct-canonical", 1, 0);
        let identity =
            process_viewing_identity_from_raw_seed_for_test(NetworkId::Testnet, &[0; 32]).unwrap();
        let prepared = identity
            .prepare_signing_round_zero(
                SpendPolicyV2::provisional(NetworkId::Testnet),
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
        let observed = prepared.review().binding();
        let operation = prepared.approve(observed).unwrap();
        let lease = *operation.lease_bytes();
        reset_bundle_sign_observer();
        let completed = operation.finish(&lease, &identity, &[0; 32]).unwrap();
        assert_eq!(bundle_sign_observer(), 1);
        assert_eq!(completed.response().children().len(), 1);
        assert_eq!(
            completed.canonical_response(),
            completed.response().encode_sensitive().unwrap().as_slice()
        );
        assert_eq!(
            completed.candidate().digest(),
            completed
                .response()
                .accepted_prefix_digest()
                .as_bytes()
                .to_owned()
        );
    }

    #[test]
    fn signing_round_preserves_resource_classification_through_prepare_and_finish() {
        let resource_errors = [
            SpendError::ResourceBytes("bounded test".to_owned()),
            SpendError::ResourceCollections,
            SpendError::OnlineProvenResourceBytes,
            SpendError::ResourceActions,
            SpendError::ResourceSignatures,
            SpendError::ResourceReviewItems,
            SpendError::ResourceReviewBytes,
        ];
        for error in resource_errors {
            assert_eq!(
                map_member_prepare_error(MemberError::Spend(error)),
                SigningRoundPrepareError::ResourceLimit
            );
        }
        assert_eq!(
            map_member_finish_error(
                MemberError::Spend(SpendError::ResourceReviewBytes),
                SigningRoundFinishError::Revalidation,
            ),
            SigningRoundFinishError::ResourceLimit
        );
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

        let (_fixture, request) = fixture_round("direct-canonical", 1, 0);
        let identity =
            process_viewing_identity_from_raw_seed_for_test(NetworkId::Testnet, &[0; 32]).unwrap();
        let prepared = identity
            .prepare_signing_round_zero(
                SpendPolicyV2::provisional(NetworkId::Testnet),
                request,
                round_limits(),
            )
            .unwrap();
        let observed = prepared.review().binding();
        let operation = prepared.approve(observed).unwrap();
        let lease = *operation.lease_bytes();
        reset_bundle_sign_observer();
        fail_next_signing_round_finish_with_resource_limit();
        assert!(matches!(
            operation.finish(&lease, &identity, &[0; 32]),
            Err(SigningRoundFinishError::ResourceLimit)
        ));
        assert_eq!(bundle_sign_observer(), 0);
    }

    #[test]
    fn signing_round_revalidates_every_member_before_first_signature() {
        for failing in 0..3 {
            let (_fixture, request) = fixture_round("consolidation", 3, 2);
            let identity =
                process_viewing_identity_from_raw_seed_for_test(NetworkId::Testnet, &[0; 32])
                    .unwrap();
            let mut prepared = identity
                .prepare_signing_round_zero(
                    SpendPolicyV2::provisional(NetworkId::Testnet),
                    request,
                    round_limits(),
                )
                .unwrap();
            prepared.state.members[failing].invalidate_review_hash_for_test();
            let binding = prepared.review().binding();
            let operation = prepared.approve(binding).unwrap();
            let lease = *operation.lease_bytes();
            reset_bundle_sign_observer();
            assert!(matches!(
                operation.finish(&lease, &identity, &[0; 32]),
                Err(SigningRoundFinishError::Revalidation)
            ));
            assert_eq!(bundle_sign_observer(), 0);
        }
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
        let policy = SpendPolicyV2::provisional(NetworkId::Testnet);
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
            let binding = prepared.review().binding();
            let operation = prepared.approve(binding).unwrap();
            let lease = *operation.lease_bytes();
            let completed = operation.finish(&lease, &identity, &[0; 32]).unwrap();
            let (_, candidate) = completed.into_publication_parts();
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
        let policy = SpendPolicyV2::provisional(NetworkId::Testnet);
        let first = request_for_round(&fixture, &manifest, 0, None);
        let prepared = identity
            .prepare_signing_round_zero(policy, first, round_limits())
            .unwrap();
        let binding = prepared.review().binding();
        let operation = prepared.approve(binding).unwrap();
        let lease = *operation.lease_bytes();
        let first = operation.finish(&lease, &identity, &[0; 32]).unwrap();
        let (_, prior) = first.into_publication_parts();
        let prior = Arc::new(prior);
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
                seal_protocol::logical_manifest::LogicalManifestDigest::new([0x66; 32]),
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
            .prepare_signing_round_continuation(
                policy,
                correct.clone(),
                Arc::clone(&prior),
                round_limits(),
            )
            .unwrap();
        assert!(Arc::ptr_eq(prepared.prior.as_ref().unwrap(), &prior));
        let binding = prepared.review().binding();
        let operation = prepared.approve(binding).unwrap();
        assert!(Arc::ptr_eq(
            operation.prepared.prior.as_ref().unwrap(),
            &prior
        ));
        let lease = *operation.lease_bytes();
        reset_bundle_sign_observer();
        fail_next_signing_round_finish_with_resource_limit();
        assert!(matches!(
            operation.finish(&lease, &identity, &[0; 32]),
            Err(SigningRoundFinishError::ResourceLimit)
        ));
        assert_eq!(bundle_sign_observer(), 0);
        assert_eq!(prior.digest(), prior_digest);
        assert_eq!(prior.state.inner.canonical_cbor(), prior_canonical);

        let mut prepared = identity
            .prepare_signing_round_continuation(
                policy,
                correct.clone(),
                Arc::clone(&prior),
                round_limits(),
            )
            .unwrap();
        prepared.state.members[1].invalidate_review_hash_for_test();
        let binding = prepared.review().binding();
        let operation = prepared.approve(binding).unwrap();
        let lease = *operation.lease_bytes();
        reset_bundle_sign_observer();
        assert!(matches!(
            operation.finish(&lease, &identity, &[0; 32]),
            Err(SigningRoundFinishError::Revalidation)
        ));
        assert_eq!(bundle_sign_observer(), 0);
        assert_eq!(prior.digest(), prior_digest);
        assert_eq!(prior.state.inner.canonical_cbor(), prior_canonical);

        let prepared = identity
            .prepare_signing_round_continuation(policy, correct, Arc::clone(&prior), round_limits())
            .unwrap();
        let expected_coordinates = prepared
            .state
            .members
            .iter()
            .map(|member| {
                member
                    .required_signatures()
                    .iter()
                    .map(|location| {
                        (
                            pool_from_review(location.pool).unwrap(),
                            location.action_index,
                        )
                    })
                    .collect::<Vec<_>>()
            })
            .collect::<Vec<_>>();
        let binding = prepared.review().binding();
        let operation = prepared.approve(binding).unwrap();
        let lease = *operation.lease_bytes();
        let completed = operation.finish(&lease, &identity, &[0; 32]).unwrap();
        assert_eq!(
            completed
                .response()
                .children()
                .iter()
                .map(|child| child.global_ordinal())
                .collect::<Vec<_>>(),
            vec![1, 2]
        );
        for (child, expected) in completed
            .response()
            .children()
            .iter()
            .zip(expected_coordinates)
        {
            assert_eq!(
                child
                    .response()
                    .signatures
                    .iter()
                    .map(|signature| (signature.pool, signature.action_index))
                    .collect::<Vec<_>>(),
                expected
            );
        }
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
                SpendPolicyV2::provisional(NetworkId::Testnet),
                later,
                round_limits(),
            ),
            Err(SigningRoundPrepareError::NotRoundZero)
        ));

        let (_fixture, request) = fixture_round("direct-canonical", 1, 0);
        let too_small = NativeSigningRoundLimits::new(1, 4096, 1, 1, 8 * 1024 * 1024, 1).unwrap();
        assert!(matches!(
            identity.prepare_signing_round_zero(
                SpendPolicyV2::provisional(NetworkId::Testnet),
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
                SpendPolicyV2::provisional(NetworkId::Testnet),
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
            NativeSigningRoundLimits::new(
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
                    SpendPolicyV2::provisional(NetworkId::Testnet),
                    request.clone(),
                    exact(),
                )
                .is_ok()
        );
        for limits in [
            NativeSigningRoundLimits::new(
                members - 1,
                facts,
                signatures,
                prefix_bytes,
                review_bytes,
                members,
            )
            .unwrap(),
            NativeSigningRoundLimits::new(
                members,
                facts - 1,
                signatures,
                prefix_bytes,
                review_bytes,
                members,
            )
            .unwrap(),
            NativeSigningRoundLimits::new(
                members,
                facts,
                signatures - 1,
                prefix_bytes,
                review_bytes,
                members,
            )
            .unwrap(),
            NativeSigningRoundLimits::new(
                members,
                facts,
                signatures,
                prefix_bytes - 1,
                review_bytes,
                members,
            )
            .unwrap(),
            NativeSigningRoundLimits::new(
                members,
                facts,
                signatures,
                prefix_bytes,
                review_bytes - 1,
                members,
            )
            .unwrap(),
            NativeSigningRoundLimits::new(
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
                    SpendPolicyV2::provisional(NetworkId::Testnet),
                    request.clone(),
                    limits,
                ),
                Err(SigningRoundPrepareError::ResourceLimit)
            ));
        }
    }

    #[test]
    fn shared_verifier_rejects_fresh_identity_mismatch_before_signing() {
        let (_fixture, request) = fixture_round("direct-canonical", 1, 0);
        let identity =
            process_viewing_identity_from_raw_seed_for_test(NetworkId::Testnet, &[0; 32]).unwrap();
        let prepared = identity
            .prepare_signing_round_zero(
                SpendPolicyV2::provisional(NetworkId::Testnet),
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

        let (_fixture, request) = fixture_round("direct-canonical", 1, 0);
        let prepared = identity
            .prepare_signing_round_zero(
                SpendPolicyV2::provisional(NetworkId::Testnet),
                request,
                round_limits(),
            )
            .unwrap();
        let binding = prepared.review().binding();
        let operation = prepared.approve(binding).unwrap();
        let lease = *operation.lease_bytes();
        let foreign =
            process_viewing_identity_from_raw_seed_for_test(NetworkId::Testnet, &[1; 32]).unwrap();
        reset_bundle_sign_observer();
        assert!(matches!(
            operation.finish(&lease, &foreign, &[1; 32]),
            Err(SigningRoundFinishError::IdentityMismatch)
        ));
        assert_eq!(bundle_sign_observer(), 0);
    }

    #[test]
    fn future_round_parents_require_current_verified_ownership() {
        use crate::spend_v2::OutputRoleV2;
        use crate::transparent_inputs::{
            ReviewedTransparentOutput, TransparentOutputClassification,
        };
        use crate::verified_graph::{
            RetainedGraphFacts, RetainedShieldedOutput, RetainedTransparentOutput,
        };
        use seal_protocol::{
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
            role: Some(OutputRoleV2::ExternalPayment),
            note_commitment: [6; 32],
        });
        assert_eq!(
            reject_unproven_future_transparent_parents(&orchard, &orchard.rounds()[0], &facts),
            Err(SigningRoundPrepareError::Graph)
        );
        facts.shielded_outputs[0].role = Some(OutputRoleV2::OwnedExternalPayment);
        assert!(
            reject_unproven_future_transparent_parents(&orchard, &orchard.rounds()[0], &facts)
                .is_ok()
        );
    }
}
