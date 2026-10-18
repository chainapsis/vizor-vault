//! Privileged operation ownership for direct native custody adapters.
//!
//! This module does not authenticate the user. The mobile owner checks its
//! original deadline and native lifecycle, and a trusted platform adapter must
//! obtain the borrowed bytes through the approved protected key-access operation.
//! Neither this surface nor its lease is exposed through the Dart JSON bridge.

#[cfg(feature = "native-vault")]
use std::sync::Arc;

#[cfg(feature = "native-vault")]
use seal_protocol::{
    ActionSignature, MAX_ACTION_SIGNATURES, PoolId, UrFragmentEncoder,
    logical_manifest::{LogicalManifestRound, LogicalSigningManifest},
    signing_round::{
        AcceptedPrefixDigest, SigningRoundRequest, SigningRoundResponse, SigningRoundResponseItem,
    },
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
    ValidatedIndependentSpendBundle, sign_independent_spend_bundle_authorized,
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
    native_vault::{VaultProcessViewingIdentity, VaultViewingIdentityBinding},
    spend_v2::{
        OutputRoleV2, SpendError, SpendPolicyV2, SpendScopeV2, revalidate_bundle_member,
        sign_revalidated_bundle_member,
    },
    transparent_inputs::TransparentOutputClassification,
    verified_graph::prefix::{ComputedNativePrefix, PrefixError, compute_prefix_round},
    verified_graph::{GraphCheckError, OrderedValidatedMember, RetainedGraphFacts},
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

    #[cfg(feature = "native-vault")]
    pub(crate) fn account_commitment(&self) -> seal_protocol::AccountCommitment {
        self.request.request().account_commitment
    }

    /// Consumes the entire operation on every terminal outcome.
    pub(crate) fn finish(
        self,
        candidate: &[u8; 32],
        authenticated_bytes: &[u8],
    ) -> Result<seal_protocol::independent_spend_bundle::IndependentSpendBundleResponse, FinishError>
    {
        if !self.matches_lease(candidate) {
            return Err(FinishError::LeaseMismatch);
        }
        sign_independent_spend_bundle_authorized(self.request, authenticated_bytes)
            .map_err(|_| FinishError::SigningFailed)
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
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SigningRoundLimitError {
    Zero,
}

/// Explicit caller-supplied bounds for one native round. This type has no
/// product defaults and is not a wire or persistence format.
#[cfg(feature = "native-vault")]
pub struct NativeSigningRoundLimits {
    max_members: usize,
    max_facts: usize,
    max_signatures: usize,
    max_prefix_bytes: usize,
    max_review_bytes: usize,
    max_response_items: usize,
}

#[cfg(feature = "native-vault")]
impl NativeSigningRoundLimits {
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

#[cfg(feature = "native-vault")]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SigningRoundReviewBinding([u8; 32]);

#[cfg(feature = "native-vault")]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SigningRoundPoolReview {
    pool: PoolId,
    input_zat: u64,
    owned_output_zat: u64,
    external_output_zat: u64,
    net_zat: i128,
}

#[cfg(feature = "native-vault")]
impl SigningRoundPoolReview {
    pub const fn pool(&self) -> PoolId {
        self.pool
    }
    pub const fn input_zat(&self) -> u64 {
        self.input_zat
    }
    /// Gross verified owned outputs in this pool. This includes any output
    /// consumed by another member in the same round and is not a terminal
    /// "stays with you" amount.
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

#[cfg(feature = "native-vault")]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SigningRoundVerifiedIntermediate {
    parent_ordinal: u32,
    pool: PoolId,
    action_index: u32,
    value_zat: u64,
}

#[cfg(feature = "native-vault")]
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

#[cfg(feature = "native-vault")]
pub struct SigningRoundReview {
    binding: SigningRoundReviewBinding,
    pools: Vec<SigningRoundPoolReview>,
    verified_intermediates: Vec<SigningRoundVerifiedIntermediate>,
    fee_zat: u64,
    total_leaving_zat: u64,
}

#[cfg(feature = "native-vault")]
impl SigningRoundReview {
    pub const fn binding(&self) -> SigningRoundReviewBinding {
        self.binding
    }
    pub fn pools(&self) -> &[SigningRoundPoolReview] {
        &self.pools
    }
    /// Native-verified same-round parent outputs consumed by another member.
    /// Member reviews remain exact ledger details; product rendering can use
    /// these coordinates to avoid presenting an intermediate as a recipient.
    pub fn verified_intermediates(&self) -> &[SigningRoundVerifiedIntermediate] {
        &self.verified_intermediates
    }
    pub const fn fee_zat(&self) -> u64 {
        self.fee_zat
    }
    pub const fn total_leaving_zat(&self) -> u64 {
        self.total_leaving_zat
    }
}

#[cfg(feature = "native-vault")]
impl SigningRoundReviewBinding {
    pub const fn as_bytes(&self) -> &[u8; 32] {
        &self.0
    }
}

#[cfg(feature = "native-vault")]
#[derive(Debug, PartialEq, Eq)]
pub enum SigningRoundPrepareError {
    NotRoundZero,
    Binding,
    Validation,
    Graph,
    FutureTransparentDependencyUnproven,
    Conservation,
    ResourceLimit,
    Arithmetic,
}

#[cfg(feature = "native-vault")]
#[derive(Debug, PartialEq, Eq)]
pub enum SigningRoundApprovalError {
    BindingMismatch,
    EntropyUnavailable,
}

#[cfg(feature = "native-vault")]
#[derive(Debug, PartialEq, Eq)]
pub enum SigningRoundProjectionError {
    ResourceLimit,
    Protocol,
}

#[cfg(feature = "native-vault")]
pub struct SigningRoundResponseProjection {
    canonical_bytes: usize,
    fragment_count: usize,
}

#[cfg(feature = "native-vault")]
impl SigningRoundResponseProjection {
    pub const fn canonical_bytes(&self) -> usize {
        self.canonical_bytes
    }

    pub const fn fragment_count(&self) -> usize {
        self.fragment_count
    }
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
    inner: ComputedNativePrefix,
    manifest: Arc<LogicalSigningManifest>,
}

#[cfg(feature = "native-vault")]
impl ComputedSigningPrefix {
    pub fn digest(&self) -> [u8; 32] {
        self.inner.digest()
    }

    pub(crate) const fn accepted_round_index(&self) -> u32 {
        self.inner.accepted_round_index()
    }

    pub(crate) const fn next_ordinal(&self) -> u32 {
        self.inner.next_ordinal()
    }

    pub(crate) fn manifest(&self) -> &LogicalSigningManifest {
        &self.manifest
    }

    pub(crate) fn native_prefix(&self) -> &ComputedNativePrefix {
        &self.inner
    }
}

#[cfg(feature = "native-vault")]
pub struct PreparedSigningRound {
    request: SigningRoundRequest,
    members: Vec<ValidatedSpendV2>,
    candidate: ComputedNativePrefix,
    prior: Option<Arc<ComputedSigningPrefix>>,
    identity: VaultViewingIdentityBinding,
    review: SigningRoundReview,
    limits: NativeSigningRoundLimits,
}

#[cfg(feature = "native-vault")]
impl PreparedSigningRound {
    pub fn review(&self) -> &SigningRoundReview {
        &self.review
    }

    pub fn projected_prefix_digest(&self) -> [u8; 32] {
        self.candidate.digest()
    }

    /// Whether this validated round is the final partition in the retained
    /// canonical manifest. Later-round wire metadata cannot supply this fact.
    pub fn final_round(&self) -> bool {
        let manifest = self
            .prior
            .as_deref()
            .map(ComputedSigningPrefix::manifest)
            .or_else(|| self.request.manifest());
        usize::try_from(self.request.round_index())
            .ok()
            .and_then(|index| index.checked_add(1))
            .zip(manifest.map(|manifest| manifest.rounds().len()))
            .is_some_and(|(next, count)| next == count)
    }

    /// Returns exact validator-produced current-member reviews in signing
    /// order. Raw PCZT and viewing context remain inaccessible.
    pub fn member_reviews(
        &self,
    ) -> impl ExactSizeIterator<Item = (u32, &crate::spend_v2::SpendReviewV2)> {
        self.members
            .iter()
            .zip(self.request.children())
            .map(|(member, child)| (child.global_ordinal(), member.review()))
    }

    /// Projects the exact typed response shape without exposing the private
    /// requests or creating signing authority. Dummy signature bytes are owned
    /// by response items and wiped when this call returns.
    pub fn response_projection(
        &self,
        fragment_data_bytes: usize,
    ) -> Result<SigningRoundResponseProjection, SigningRoundProjectionError> {
        let mut items = Vec::new();
        items
            .try_reserve_exact(self.members.len())
            .map_err(|_| SigningRoundProjectionError::ResourceLimit)?;
        for (member, child) in self.members.iter().zip(self.request.children()) {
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
            let request = child.request();
            items.push(SigningRoundResponseItem::new(
                child.global_ordinal(),
                SigningResponse {
                    request_id: request.request_id,
                    account_commitment: request.account_commitment,
                    request_digest: request.request_digest,
                    review_hash: *member.review_hash(),
                    signatures,
                },
            ));
        }
        let response = SigningRoundResponse::new(
            &self.request,
            ReviewHash::new(*self.review.binding.as_bytes()),
            AcceptedPrefixDigest::new(self.candidate.digest()),
            items,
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

    /// Encodes the exact validator-produced member reviews for the native
    /// review owner. This is an internal Rust payload, not a protocol message.
    pub fn encode_member_review_payload(
        &self,
    ) -> Result<Zeroizing<Vec<u8>>, SigningRoundProjectionError> {
        let mut encoded = Zeroizing::new(Vec::new());
        encoded
            .try_reserve_exact(9)
            .map_err(|_| SigningRoundProjectionError::ResourceLimit)?;
        encoded.extend_from_slice(b"SRVW\x01");
        encoded.extend_from_slice(
            &u32::try_from(self.members.len())
                .map_err(|_| SigningRoundProjectionError::ResourceLimit)?
                .to_be_bytes(),
        );
        for (member, child) in self.members.iter().zip(self.request.children()) {
            let review = Zeroizing::new(
                member
                    .canonical_review_bytes()
                    .map_err(|_| SigningRoundProjectionError::Protocol)?,
            );
            let next = encoded
                .len()
                .checked_add(8)
                .and_then(|value| value.checked_add(review.len()))
                .ok_or(SigningRoundProjectionError::ResourceLimit)?;
            if next > self.limits.max_review_bytes {
                return Err(SigningRoundProjectionError::ResourceLimit);
            }
            encoded
                .try_reserve_exact(
                    8usize
                        .checked_add(review.len())
                        .ok_or(SigningRoundProjectionError::ResourceLimit)?,
                )
                .map_err(|_| SigningRoundProjectionError::ResourceLimit)?;
            encoded.extend_from_slice(&child.global_ordinal().to_be_bytes());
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
        if observed != self.review.binding {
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

    pub(crate) fn finish(
        self,
        candidate_lease: &[u8; 32],
        fresh_identity: &VaultProcessViewingIdentity,
        seed: &[u8],
    ) -> Result<CompletedSigningRound, SigningRoundFinishError> {
        if self.lease.0 != *candidate_lease {
            return Err(SigningRoundFinishError::LeaseMismatch);
        }
        let PreparedSigningRound {
            request,
            members,
            candidate: prepared_candidate,
            prior,
            identity,
            review: prepared_review,
            limits,
        } = self.prepared;
        if identity != fresh_identity.binding() {
            return Err(SigningRoundFinishError::IdentityMismatch);
        }
        let mut fresh = Vec::new();
        fresh
            .try_reserve_exact(members.len())
            .map_err(|_| SigningRoundFinishError::ResourceLimit)?;
        for member in members {
            fresh.push(revalidate_bundle_member(member, seed).map_err(|error| {
                map_spend_finish_error(error, SigningRoundFinishError::Revalidation)
            })?);
        }
        #[cfg(test)]
        if SIGNING_ROUND_FINISH_RESOURCE_FAULT.with(|fault| fault.replace(false)) {
            return Err(SigningRoundFinishError::ResourceLimit);
        }
        let mut refs = Vec::new();
        refs.try_reserve_exact(fresh.len())
            .map_err(|_| SigningRoundFinishError::ResourceLimit)?;
        for (child, member) in request.children().iter().zip(&fresh) {
            refs.push(OrderedValidatedMember {
                global_ordinal: child.global_ordinal(),
                validated: member.validated(),
            });
        }
        let (candidate, review) = {
            let manifest = match &prior {
                Some(prefix) => prefix.manifest(),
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
            let candidate = compute_prefix_round(
                manifest,
                round,
                prior.as_deref().map(ComputedSigningPrefix::native_prefix),
                &refs,
                limits.max_prefix_bytes,
            )
            .map_err(map_prefix_finish_error)?;
            enforce_future_parent_ownership(manifest, round, candidate.graph())
                .map_err(map_aggregate_finish_error)?;
            let review = aggregate_review(&request, manifest, round, &candidate, &refs, &limits)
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
                .try_reserve_exact(member.validated().required_signatures().len())
                .map_err(|_| SigningRoundFinishError::ResourceLimit)?;
            for location in member.validated().required_signatures() {
                coordinates.push((
                    pool_from_review(location.pool)
                        .map_err(|_| SigningRoundFinishError::BindingMismatch)?,
                    location.action_index,
                ));
            }
            expected.push((child.global_ordinal(), coordinates));
        }
        let mut items = Vec::new();
        items
            .try_reserve_exact(fresh.len())
            .map_err(|_| SigningRoundFinishError::ResourceLimit)?;
        for ((ordinal, expected), member) in expected.into_iter().zip(fresh) {
            let signed = sign_revalidated_bundle_member(member, seed)
                .map_err(|error| map_spend_finish_error(error, SigningRoundFinishError::Signing))?;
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
                inner: candidate,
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
    prepare_signing_round(identity, policy, request, None, limits)
}

#[cfg(feature = "native-vault")]
pub(crate) fn prepare_signing_round_continuation(
    identity: &VaultProcessViewingIdentity,
    policy: SpendPolicyV2,
    request: SigningRoundRequest,
    prior: Arc<ComputedSigningPrefix>,
    limits: NativeSigningRoundLimits,
) -> Result<PreparedSigningRound, SigningRoundPrepareError> {
    prepare_signing_round(identity, policy, request, Some(prior), limits)
}

#[cfg(feature = "native-vault")]
fn prepare_signing_round(
    identity: &VaultProcessViewingIdentity,
    policy: SpendPolicyV2,
    request: SigningRoundRequest,
    prior: Option<Arc<ComputedSigningPrefix>>,
    limits: NativeSigningRoundLimits,
) -> Result<PreparedSigningRound, SigningRoundPrepareError> {
    match &prior {
        None if request.round_index() == 0
            && request.expected_prefix_digest().is_none()
            && request.manifest().is_some() => {}
        None => return Err(SigningRoundPrepareError::NotRoundZero),
        Some(prefix)
            if request.manifest().is_none()
                && request.round_index()
                    == prefix
                        .accepted_round_index()
                        .checked_add(1)
                        .ok_or(SigningRoundPrepareError::Arithmetic)?
                && request.expected_prefix_digest()
                    == Some(AcceptedPrefixDigest::new(prefix.digest())) => {}
        Some(_) => return Err(SigningRoundPrepareError::Binding),
    }
    if request.network() != policy.network
        || request.network() != identity.paired_account().network()
        || request.account_commitment() != identity.paired_account().account_commitment()
    {
        return Err(SigningRoundPrepareError::Binding);
    }
    if request.children().len() > limits.max_members
        || request.children().len() > limits.max_response_items
    {
        return Err(SigningRoundPrepareError::ResourceLimit);
    }
    let manifest = match &prior {
        Some(prefix) => prefix.manifest(),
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
            .map_or(0, ComputedSigningPrefix::next_ordinal)
    {
        return Err(SigningRoundPrepareError::Binding);
    }
    let mut members = Vec::new();
    members
        .try_reserve_exact(request.children().len())
        .map_err(|_| SigningRoundPrepareError::ResourceLimit)?;
    for child in request.children() {
        members.push(
            identity
                .transparent_operation()
                .validate_member(policy, child.request(), SpendScopeV2::Single)
                .map_err(map_spend_prepare_error)?,
        );
    }
    let fact_count = members
        .iter()
        .try_fold(0usize, |sum, member| {
            let facts = member.verified_facts();
            sum.checked_add(facts.shielded_inputs().len())
                .and_then(|v| v.checked_add(facts.shielded_outputs().len()))
                .and_then(|v| v.checked_add(facts.transparent_inputs().len()))
                .and_then(|v| v.checked_add(facts.transparent_outputs().len()))
        })
        .ok_or(SigningRoundPrepareError::Arithmetic)?;
    let signature_count = members
        .iter()
        .try_fold(0usize, |sum, member| {
            sum.checked_add(member.required_signatures().len())
        })
        .ok_or(SigningRoundPrepareError::Arithmetic)?;
    if fact_count > limits.max_facts
        || signature_count > limits.max_signatures
        || signature_count > MAX_ACTION_SIGNATURES
    {
        return Err(SigningRoundPrepareError::ResourceLimit);
    }
    if member_resource_bytes(&members)? > limits.max_review_bytes {
        return Err(SigningRoundPrepareError::ResourceLimit);
    }
    let mut refs = Vec::new();
    refs.try_reserve_exact(members.len())
        .map_err(|_| SigningRoundPrepareError::ResourceLimit)?;
    for (child, validated) in request.children().iter().zip(&members) {
        refs.push(OrderedValidatedMember {
            global_ordinal: child.global_ordinal(),
            validated,
        });
    }
    let candidate = compute_prefix_round(
        manifest,
        round,
        prior.as_deref().map(ComputedSigningPrefix::native_prefix),
        &refs,
        limits.max_prefix_bytes,
    )
    .map_err(map_prefix_prepare_error)?;
    enforce_future_parent_ownership(manifest, round, candidate.graph())?;
    let review = aggregate_review(&request, manifest, round, &candidate, &refs, &limits)?;
    Ok(PreparedSigningRound {
        request,
        members,
        candidate,
        prior,
        identity: identity.binding(),
        review,
        limits,
    })
}

#[cfg(feature = "native-vault")]
fn member_resource_bytes(members: &[ValidatedSpendV2]) -> Result<usize, SigningRoundPrepareError> {
    members
        .iter()
        .try_fold(0usize, |total, member| {
            let scripts = member
                .verified_facts()
                .transparent_outputs()
                .iter()
                .try_fold(0usize, |scripts, output| {
                    scripts.checked_add(output.script_pubkey.len())
                })?;
            total
                .checked_add(member.review().resource_usage.review_cbor_bytes as usize)
                .and_then(|value| value.checked_add(scripts))
                .and_then(|value| value.checked_add(164))
                .and_then(|value| {
                    value.checked_add(member.required_signatures().len().checked_mul(5)?)
                })
        })
        .ok_or(SigningRoundPrepareError::Arithmetic)
}

#[cfg(feature = "native-vault")]
fn map_prefix_prepare_error(error: PrefixError) -> SigningRoundPrepareError {
    match error {
        PrefixError::EncodingBound
        | PrefixError::GrowthOverflow
        | PrefixError::Graph(GraphCheckError::GrowthOverflow) => {
            SigningRoundPrepareError::ResourceLimit
        }
        _ => SigningRoundPrepareError::Graph,
    }
}

#[cfg(feature = "native-vault")]
fn spend_error_is_resource(error: &SpendError) -> bool {
    matches!(
        error,
        SpendError::ResourceBytes(_)
            | SpendError::ResourceCollections
            | SpendError::OnlineProvenResourceBytes
            | SpendError::ResourceActions
            | SpendError::ResourceSignatures
            | SpendError::ResourceReviewItems
            | SpendError::ResourceReviewBytes
    )
}

#[cfg(feature = "native-vault")]
fn map_spend_prepare_error(error: SpendError) -> SigningRoundPrepareError {
    if spend_error_is_resource(&error) {
        SigningRoundPrepareError::ResourceLimit
    } else {
        SigningRoundPrepareError::Validation
    }
}

#[cfg(feature = "native-vault")]
fn map_spend_finish_error(
    error: SpendError,
    fallback: SigningRoundFinishError,
) -> SigningRoundFinishError {
    if spend_error_is_resource(&error) {
        SigningRoundFinishError::ResourceLimit
    } else {
        fallback
    }
}

#[cfg(feature = "native-vault")]
fn map_prefix_finish_error(error: PrefixError) -> SigningRoundFinishError {
    match error {
        PrefixError::EncodingBound
        | PrefixError::GrowthOverflow
        | PrefixError::Graph(GraphCheckError::GrowthOverflow) => {
            SigningRoundFinishError::ResourceLimit
        }
        _ => SigningRoundFinishError::BindingMismatch,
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

#[cfg(feature = "native-vault")]
fn reject_unproven_future_transparent_parents(
    manifest: &seal_protocol::logical_manifest::LogicalSigningManifest,
    round: &seal_protocol::logical_manifest::LogicalManifestRound,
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
                    Some(OutputRoleV2::OwnedExternalPayment | OutputRoleV2::OwnedInternal)
                )
            {
                return Err(SigningRoundPrepareError::Graph);
            }
        }
    }
    Ok(())
}

#[cfg(feature = "native-vault")]
fn enforce_future_parent_ownership(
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

#[cfg(all(test, feature = "native-vault"))]
thread_local! {
    static SKIP_NEXT_PREPARE_FUTURE_PARENT_GUARD: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

#[cfg(all(test, feature = "native-vault"))]
fn skip_next_prepare_future_parent_guard_for_test() {
    SKIP_NEXT_PREPARE_FUTURE_PARENT_GUARD.with(|skip| skip.set(true));
}

#[cfg(feature = "native-vault")]
fn aggregate_review(
    request: &SigningRoundRequest,
    manifest: &LogicalSigningManifest,
    round: &LogicalManifestRound,
    candidate: &ComputedNativePrefix,
    members: &[OrderedValidatedMember<'_>],
    limits: &NativeSigningRoundLimits,
) -> Result<SigningRoundReview, SigningRoundPrepareError> {
    use sha2::{Digest as _, Sha256};
    let mut inputs = [0u64; 4];
    let mut owned = [0u64; 4];
    let mut external = [0u64; 4];
    let mut fee = 0u64;
    let current_child_edges = manifest.edges().iter().filter(|edge| {
        edge.child_ordinal() >= round.start_ordinal()
            && edge.child_ordinal() < round.end_ordinal_exclusive()
    });
    let same_round_edges = current_child_edges.clone().filter(|edge| {
        edge.parent_ordinal() >= round.start_ordinal()
            && edge.parent_ordinal() < round.end_ordinal_exclusive()
    });
    for member in members {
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
                Some(OutputRoleV2::ExternalPayment) => {
                    external[index] = external[index]
                        .checked_add(output.value_zat())
                        .ok_or(SigningRoundPrepareError::Arithmetic)?
                }
                Some(OutputRoleV2::OwnedExternalPayment | OutputRoleV2::OwnedInternal) => {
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
        }
    }
    let pools_ids = [PoolId::Transparent, PoolId::Orchard, PoolId::Ironwood];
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
        for output in &member.validated.review().outputs {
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
        fee_zat: fee,
        total_leaving_zat: total_leaving,
    })
}

#[cfg(feature = "native-vault")]
fn pool_from_review(
    pool: crate::spend_v2::ReviewPoolV2,
) -> Result<PoolId, SigningRoundPrepareError> {
    match pool {
        crate::spend_v2::ReviewPoolV2::Transparent => Ok(PoolId::Transparent),
        crate::spend_v2::ReviewPoolV2::Orchard => Ok(PoolId::Orchard),
        crate::spend_v2::ReviewPoolV2::Ironwood => Ok(PoolId::Ironwood),
        crate::spend_v2::ReviewPoolV2::Sapling => Err(SigningRoundPrepareError::Validation),
    }
}

#[cfg(feature = "native-vault")]
fn pool_index(pool: PoolId) -> Result<usize, SigningRoundPrepareError> {
    match pool {
        PoolId::Transparent => Ok(0),
        PoolId::Sapling => Err(SigningRoundPrepareError::Validation),
        PoolId::Orchard => Ok(2),
        PoolId::Ironwood => Ok(3),
    }
}

#[cfg(test)]
#[path = "native_operation/round_fixture_tests.rs"]
mod round_fixture_tests;

#[cfg(test)]
mod tests {
    use super::*;
    use crate::independent_batch::{IndependentBatchPolicy, validate_independent_batch_request};
    use crate::multiple_recipient::{
        MultipleRecipientPolicy, validate_multiple_recipient_signing_request,
    };
    use crate::native_vault::process_viewing_identity_from_raw_seed_for_test;
    use crate::spend_v2::{SpendPolicyV2, SpendScopeV2, validate_spend_v2};
    use crate::spend_v2::{bundle_sign_observer, reset_bundle_sign_observer};
    use crate::verified_graph::tests::load_fixture;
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
        assert_eq!(prepared.member_reviews().len(), 1);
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
                map_spend_prepare_error(error),
                SigningRoundPrepareError::ResourceLimit
            );
        }
        assert_eq!(
            map_spend_finish_error(
                SpendError::ResourceReviewBytes,
                SigningRoundFinishError::Revalidation,
            ),
            SigningRoundFinishError::ResourceLimit
        );
        assert_eq!(
            map_prefix_finish_error(PrefixError::EncodingBound),
            SigningRoundFinishError::ResourceLimit
        );
        assert_eq!(
            map_prefix_finish_error(PrefixError::GrowthOverflow),
            SigningRoundFinishError::ResourceLimit
        );
        assert_eq!(
            map_prefix_prepare_error(PrefixError::Graph(GraphCheckError::GrowthOverflow)),
            SigningRoundPrepareError::ResourceLimit
        );
        assert_eq!(
            map_prefix_finish_error(PrefixError::Graph(GraphCheckError::GrowthOverflow)),
            SigningRoundFinishError::ResourceLimit
        );
        assert_eq!(
            map_aggregate_finish_error(SigningRoundPrepareError::Arithmetic),
            SigningRoundFinishError::ResourceLimit
        );
        assert_eq!(
            map_spend_finish_error(
                SpendError::SeedMismatch,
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
            prepared.members[failing].invalidate_review_hash_for_test();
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
                assert!(Arc::ptr_eq(&prior.manifest, &candidate.manifest));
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
        let prior_canonical = prior.inner.canonical_cbor().to_vec();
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
            assert_eq!(prior.inner.canonical_cbor(), prior_canonical);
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
        assert_eq!(prior.inner.canonical_cbor(), prior_canonical);

        let mut prepared = identity
            .prepare_signing_round_continuation(
                policy,
                correct.clone(),
                Arc::clone(&prior),
                round_limits(),
            )
            .unwrap();
        prepared.members[1].invalidate_review_hash_for_test();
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
        assert_eq!(prior.inner.canonical_cbor(), prior_canonical);

        let prepared = identity
            .prepare_signing_round_continuation(policy, correct, Arc::clone(&prior), round_limits())
            .unwrap();
        let expected_coordinates = prepared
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
        assert_eq!(prior.inner.canonical_cbor(), prior_canonical);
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
        let members = prepared.members.len();
        let facts = prepared.members.iter().fold(0usize, |sum, member| {
            let verified = member.verified_facts();
            sum + verified.shielded_inputs().len()
                + verified.shielded_outputs().len()
                + verified.transparent_inputs().len()
                + verified.transparent_outputs().len()
        });
        let signatures = prepared
            .members
            .iter()
            .map(|member| member.required_signatures().len())
            .sum::<usize>();
        let prefix_bytes = prepared.candidate.canonical_cbor().len();
        let aggregate_review_bytes = prepared
            .members
            .iter()
            .try_fold(prefix_bytes, |total, member| {
                total
                    .checked_add(member.review().resource_usage.review_cbor_bytes as usize)
                    .and_then(|value| value.checked_add(164))
                    .and_then(|value| {
                        value.checked_add(member.required_signatures().len().checked_mul(5)?)
                    })
            })
            .and_then(|value| value.checked_add(prepared.review.pools.len() * 49))
            .and_then(|value| value.checked_add(prepared.review.verified_intermediates.len() * 17))
            .unwrap();
        let review_bytes =
            aggregate_review_bytes.max(member_resource_bytes(&prepared.members).unwrap());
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
    fn signing_round_approval_and_fresh_identity_are_terminally_bound() {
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
        use crate::transparent_inputs::{
            ReviewedTransparentOutput, TransparentOutputClassification,
        };
        use crate::verified_graph::{
            RetainedGraphFacts, RetainedShieldedOutput, RetainedTransparentOutput,
        };
        use seal_protocol::{
            AccountCommitment, RequestDigest,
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
