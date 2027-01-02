//! Versioned validation and signing for a single Vizor-produced transaction.
//!
//! This module deliberately accepts no host-authored review summary. Every review
//! field and required signature location is derived from the immutable PCZT and
//! the paired account viewing keys.

use orchard::{
    Note, keys::Scope, note::ExtractedNoteCommitment, pczt::VerifyError, value::NoteValue,
};
#[cfg(test)]
use pczt::roles::signer::Signer;
use pczt::{Pczt, roles::verifier::Verifier};
#[cfg(test)]
use sha2::{Digest as _, Sha256};
use std::{borrow::Cow, collections::BTreeSet};
use thiserror::Error;
use zcash_keys::address::Address as ZcashAddress;
use zcash_primitives::transaction::fees::zip317::P2PKH_STANDARD_OUTPUT_SIZE;
use zcash_protocol::{
    constants::{V5_TX_VERSION, V5_VERSION_GROUP_ID, V6_TX_VERSION, V6_VERSION_GROUP_ID},
    value::MAX_MONEY,
};

use crate::transparent_inputs::{
    ReviewedTransparentInput, ReviewedTransparentOutput, TransparentAccountContext,
    TransparentInputError, TransparentOutputClassification, validate_transparent_inputs,
    verify_transparent_input_signature,
};
use crate::verified_facts::{
    VerifiedShieldedInputFact, VerifiedShieldedOutputFact, VerifiedSpendFacts,
};
use crate::{
    AccountContext, MemoKind, ReviewNetwork, bounded, classify_memo, coin_type, custom,
    decode_global, network_params, orchard_only_address, pczt_verify,
};
use vizor_vault_protocol::{
    NetworkId, PoolId, RequestDigest, RequestId, ReviewHash, SigningRequest, SigningResponse,
};
use zcash_script::script::Evaluable;
use zeroize::Zeroizing;

mod action_checks;
mod effects;
mod pools;
mod response;
mod review_encoding;

pub(crate) use pools::recover_output_memo;
use pools::{analyze_pool, analyze_transparent_outputs, capture_memos, spends_foreign_note};
pub(crate) use response::verify_shielded_signature;
#[cfg(test)]
pub(crate) use response::verify_spend_response;
use review_encoding::{encode_review_protobuf, hash_review, stabilize_review_size};

#[path = "spend/sapling.rs"]
mod sapling_spend;
pub(crate) use sapling_spend::SaplingKeyScope;
#[path = "spend/shape.rs"]
mod shape;
pub use shape::{CompactSignerView, ReviewItemRule, SpendShape, VarintBytes};
#[path = "spend/v7.rs"]
pub(crate) mod v7;

pub const SPEND_REVIEW_SCHEMA_VERSION: u8 = 1;
pub const PROVISIONAL_MAX_SIGNER_PCZT_BYTES: usize = vizor_vault_protocol::MAX_PCZT_BYTES;
pub const PROVISIONAL_MAX_ACTIONS_PER_POOL: usize =
    vizor_vault_protocol::signing_limits::MAX_ACTIONS_PER_POOL;
pub const PROVISIONAL_MAX_TOTAL_ACTIONS: usize =
    vizor_vault_protocol::signing_limits::MAX_TOTAL_ACTIONS;
pub const PROVISIONAL_MAX_REQUIRED_SIGNATURES: usize = vizor_vault_protocol::MAX_ACTION_SIGNATURES;
pub const PROVISIONAL_MAX_REVIEW_ITEMS: usize =
    vizor_vault_protocol::signing_limits::MAX_REVIEW_ITEMS;
pub const PROVISIONAL_MAX_REVIEW_PROTOBUF_BYTES: usize =
    vizor_vault_protocol::signing_limits::MAX_REVIEW_PROTOBUF_BYTES;
/// Fixed ZIP-317 revision-0 comparison baseline, not a signing fee limit.
pub const ZIP317_REV0_MARGINAL_FEE_ZAT: u64 = 5_000;
/// ZIP-317 from revision 2 on. A comparison too, not a signing fee limit.
pub const ZIP317_REV2_MARGINAL_FEE_ZAT: u64 = 1_000;

/// The marginal fee that wallets pay in the era a request names. Vault does not know the
/// chain height, and Vizor changes the rate with NU7.
const fn marginal_fee(branch: crate::SupportedConsensusBranch) -> u64 {
    match branch {
        crate::SupportedConsensusBranch::Nu6_3 => ZIP317_REV0_MARGINAL_FEE_ZAT,
        crate::SupportedConsensusBranch::Nu7
        | crate::SupportedConsensusBranch::Nu8
        | crate::SupportedConsensusBranch::Nu9 => ZIP317_REV2_MARGINAL_FEE_ZAT,
    }
}
const ZIP317_REV0_GRACE_ACTIONS: u32 = 2;
/// Display-only recovery warning boundary for terminal transparent change.
///
/// This is not an address admission limit. The highest non-hardened index
/// remains valid and signable; values strictly greater than this boundary are
/// surfaced to the user because an ordinary restore may not scan that far.
pub const TRANSPARENT_CHANGE_INDEX_WARNING_THRESHOLD: u32 =
    vizor_vault_protocol::TRANSPARENT_INDEX_WARNING_THRESHOLD;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SpendPolicy {
    pub network: NetworkId,
    pub consensus_branch: crate::TransactionBranch,
    pub max_signer_pczt_bytes: usize,
    pub max_actions_per_pool: usize,
    pub max_total_actions: usize,
    pub max_required_signatures: usize,
    pub max_review_items: usize,
    pub max_review_protobuf_bytes: usize,
}

impl SpendPolicy {
    /// Signing is paused until NU9 stabilizes. Keep validation and review
    /// available, but never let request fields or preferences opt into signing.
    pub const ONE_TIME_ADDRESS_SIGNING_AVAILABLE: bool = false;

    /// Exact NU6.3 bounds; this helper does not choose the current chain era.
    pub fn provisional(network: NetworkId) -> Self {
        Self::provisional_exact(network, crate::SupportedConsensusBranch::Nu6_3)
    }

    pub fn provisional_exact(
        network: NetworkId,
        consensus_branch: impl Into<crate::TransactionBranch>,
    ) -> Self {
        Self {
            network,
            consensus_branch: consensus_branch.into(),
            max_signer_pczt_bytes: PROVISIONAL_MAX_SIGNER_PCZT_BYTES,
            max_actions_per_pool: PROVISIONAL_MAX_ACTIONS_PER_POOL,
            max_total_actions: PROVISIONAL_MAX_TOTAL_ACTIONS,
            max_required_signatures: PROVISIONAL_MAX_REQUIRED_SIGNATURES,
            max_review_items: PROVISIONAL_MAX_REVIEW_ITEMS,
            max_review_protobuf_bytes: PROVISIONAL_MAX_REVIEW_PROTOBUF_BYTES,
        }
    }

    pub(crate) fn validate(self) -> Result<(), SpendError> {
        if self.max_signer_pczt_bytes == 0
            || self.max_signer_pczt_bytes > PROVISIONAL_MAX_SIGNER_PCZT_BYTES
        {
            return Err(SpendError::InvalidPolicy("max_signer_pczt_bytes"));
        }
        if self.max_actions_per_pool == 0
            || self.max_actions_per_pool > PROVISIONAL_MAX_ACTIONS_PER_POOL
        {
            return Err(SpendError::InvalidPolicy("max_actions_per_pool"));
        }
        if self.max_total_actions == 0 || self.max_total_actions > PROVISIONAL_MAX_TOTAL_ACTIONS {
            return Err(SpendError::InvalidPolicy("max_total_actions"));
        }
        if self.max_required_signatures == 0
            || self.max_required_signatures > PROVISIONAL_MAX_REQUIRED_SIGNATURES
        {
            return Err(SpendError::InvalidPolicy("max_required_signatures"));
        }
        if self.max_review_items == 0 || self.max_review_items > PROVISIONAL_MAX_REVIEW_ITEMS {
            return Err(SpendError::InvalidPolicy("max_review_items"));
        }
        if self.max_review_protobuf_bytes == 0
            || self.max_review_protobuf_bytes > PROVISIONAL_MAX_REVIEW_PROTOBUF_BYTES
        {
            return Err(SpendError::InvalidPolicy("max_review_protobuf_bytes"));
        }
        Ok(())
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SpendScope {
    Single,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReviewPool {
    Transparent,
    Sapling,
    Orchard,
    Ironwood,
    /// Signature coordinate only. Coin values belong to Transparent.
    QuantumSafe,
}

impl From<ReviewPool> for PoolId {
    fn from(pool: ReviewPool) -> Self {
        match pool {
            ReviewPool::Transparent => Self::Transparent,
            ReviewPool::Sapling => Self::Sapling,
            ReviewPool::Orchard => Self::Orchard,
            ReviewPool::Ironwood => Self::Ironwood,
            ReviewPool::QuantumSafe => Self::QuantumSafe,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InputAuthorization {
    Required,
    PreauthorizedDummy,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum OutputRole {
    ExternalPayment,
    OwnedExternalPayment,
    OwnedInternal,
    /// A Quantum-Safe output that names this account's receiving key. Review cannot
    /// prove the key, so the value counts as leaving; signing refuses a false claim.
    ClaimedOwnPayment,
}

impl OutputRole {
    /// Whether the value counts toward the debit that leaves the account.
    pub const fn leaves_account(self) -> bool {
        matches!(self, Self::ExternalPayment | Self::ClaimedOwnPayment)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AddressKind {
    Unified,
    Sapling,
    Transparent,
    Tex,
    /// The single-receiver address of a Quantum-Safe (post-quantum transparent) key.
    QuantumSafe,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReceiverKind {
    Transparent,
    Sapling,
    Orchard,
    /// The 32-byte key commitment of a Quantum-Safe output.
    QuantumSafe,
}

/// Verified address derivation domain; refund does not assert economic provenance.
#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AddressSource {
    Standard,
    OneTime,
    Refund,
}

impl AddressSource {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Standard => "standard",
            Self::OneTime => "one_time",
            Self::Refund => "refund",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SpendInput {
    pub pool: ReviewPool,
    pub action_index: u32,
    pub value_zat: u64,
    pub nullifier: [u8; 32],
    pub randomized_key: [u8; 32],
    pub authorization: InputAuthorization,
    pub address_source: AddressSource,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SpendOutput {
    pub pool: ReviewPool,
    pub action_index: u32,
    pub role: OutputRole,
    pub address_kind: AddressKind,
    pub receiver_kind: ReceiverKind,
    pub address: String,
    pub receiver: Vec<u8>,
    pub amount_zat: u64,
    pub memo: Option<Vec<u8>>,
    pub memo_kind: SpendMemoKind,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SpendMemoKind {
    None,
    Empty,
    Text,
    Arbitrary,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PoolBalance {
    pub pool: ReviewPool,
    pub input_zat: u64,
    pub output_zat: u64,
    pub net_zat: i128,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ActionCount {
    pub pool: ReviewPool,
    pub actions: u32,
}

/// Count of admitted zero-value shielded outputs whose optional address and
/// memo facts were not both available for a truthful typed review row.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct OpaqueZeroOutputCount {
    pub pool: ReviewPool,
    pub count: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ResourceUsage {
    pub signer_pczt_bytes: u32,
    pub total_actions: u32,
    pub required_signatures: u32,
    pub review_protobuf_bytes: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct QuantumSafeInput {
    pub receiver_kind: ReceiverKind,
    pub action_index: u32,
    pub prevout_txid: [u8; 32],
    pub prevout_index: u32,
    pub value_zat: u64,
    pub commitment: [u8; 32],
    pub key_index: u32,
    pub digest: [u8; 32],
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SpendReview {
    pub schema_version: u8,
    pub request_id: [u8; 32],
    pub request_digest: [u8; 32],
    pub network: ReviewNetwork,
    pub account_commitment: [u8; 32],
    pub transaction_version: u32,
    pub consensus_branch_id: u32,
    pub expiry_height: u32,
    pub scope: SpendScope,
    pub effect_hash: [u8; 32],
    pub shielded_sighash: [u8; 32],
    pub inputs: Vec<SpendInput>,
    /// Outpoints and per-input sighashes are distinct from shielded nullifiers.
    /// Present only in the separately authorized schema-1 operation profile.
    pub transparent_inputs: Vec<ReviewedTransparentInput>,
    pub quantum_safe_inputs: Vec<QuantumSafeInput>,
    pub outputs: Vec<SpendOutput>,
    pub opaque_zero_outputs: Vec<OpaqueZeroOutputCount>,
    pub pool_balances: Vec<PoolBalance>,
    pub fee_zat: u64,
    pub conventional_fee_zat: u64,
    pub fee_overpay_zat: u64,
    /// Local warning for a distant address in any transparent key scope.
    /// Round review excludes a verified hop spent solely on external payments.
    pub change_index_unusual: bool,
    pub external_payment_zat: u64,
    pub external_debit_zat: u64,
    pub required_signatures: Vec<SignatureLocation>,
    pub action_counts: Vec<ActionCount>,
    pub resource_usage: ResourceUsage,
}

impl SpendReview {
    pub fn fee_above_standard(&self) -> bool {
        self.fee_zat > self.conventional_fee_zat
    }
}

pub(crate) fn distant_transparent_address(
    classification: &TransparentOutputClassification,
) -> bool {
    matches!(classification,
        TransparentOutputClassification::OwnedExternal { child_index, .. }
        | TransparentOutputClassification::VerifiedChange { child_index, .. }
            if *child_index > TRANSPARENT_CHANGE_INDEX_WARNING_THRESHOLD)
}

fn transparent_change_index_unusual(output: &ReviewedTransparentOutput) -> bool {
    distant_transparent_address(&output.classification)
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SignatureLocation {
    pub pool: ReviewPool,
    pub action_index: u32,
}

/// Resolved transaction produced during exact revalidation only.
pub enum RevalidatedTransaction {
    Legacy(Box<Pczt>),
    V7(Box<pczt::v3::Pczt>),
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum ValidationTarget {
    Review,
    Response,
    Revalidation,
}

pub struct ValidatedSpend {
    // Only for a custody-free single-member round. Never handed to signing.
    response_pczt: Option<Box<Pczt>>,
    resolved: Option<RevalidatedTransaction>,
    exact_pczt: Zeroizing<Vec<u8>>,
    policy: SpendPolicy,
    request_id: RequestId,
    account_commitment: vizor_vault_protocol::AccountCommitment,
    request_digest: RequestDigest,
    review_hash: ReviewHash,
    account: AccountContext,
    transparent_context: Option<TransparentAccountContext>,
    review: SpendReview,
    verified_facts: VerifiedSpendFacts,
    /// Own Quantum-Safe keys that a version 7 member claims; signing proves them.
    pq_claims: Vec<crate::bonsai::PqOwnKeyClaim>,
}

#[cfg(test)]
fn preflight_spend_bytes(policy: SpendPolicy, bytes: &[u8]) -> Result<(), SpendError> {
    preflight_spend_bytes_with_transparent(policy, bytes, false)
}

#[cfg(test)]
fn preflight_spend_bytes_with_transparent(
    policy: SpendPolicy,
    bytes: &[u8],
    allow_transparent: bool,
) -> Result<(), SpendError> {
    let pczt = bounded::preflight_spend(bytes, policy.max_signer_pczt_bytes)
        .map_err(spend_preflight_error)?;
    validate_global(policy, &pczt)?;
    validate_shape_limits(policy, &pczt, &SpendScope::Single)?;
    if !allow_transparent && !pczt.transparent().inputs().is_empty() {
        return Err(SpendError::UnsupportedInputPool);
    }
    Ok(())
}

pub(crate) fn spend_preflight_error(error: crate::Error) -> SpendError {
    match error {
        crate::Error::UnsupportedConsensusBranch => SpendError::UnsupportedConsensusBranch,
        crate::Error::ConsensusBranchExpiry => SpendError::ConsensusBranchExpiry,
        crate::Error::ExpiryOutOfRange => SpendError::ExpiryOutOfRange,
        crate::Error::PcztTooLarge => SpendError::ResourceBytes(error.to_string()),
        crate::Error::CollectionTooLarge => SpendError::ResourceCollections,
        crate::Error::Parse(message) => SpendError::Parse(message),
        _ => SpendError::Parse(error.to_string()),
    }
}

impl ValidatedSpend {
    /// Transfers the revalidated transaction once, without retaining it during review.
    pub fn take_revalidated_transaction(&mut self) -> Result<RevalidatedTransaction, SpendError> {
        self.resolved.take().ok_or(SpendError::ReviewBinding)
    }

    pub fn pczt(&self) -> &[u8] {
        &self.exact_pczt
    }

    pub fn account_context(&self) -> &AccountContext {
        &self.account
    }

    pub fn transparent_context(&self) -> Option<&TransparentAccountContext> {
        self.transparent_context.as_ref()
    }

    /// Revalidates the exact retained request and review without native authority.
    pub fn revalidate_exact(self) -> Result<Self, SpendError> {
        revalidate_validated_spend(self)
    }

    pub fn request_id(&self) -> &RequestId {
        &self.request_id
    }
    pub fn request_digest(&self) -> &RequestDigest {
        &self.request_digest
    }
    pub fn review_hash(&self) -> &ReviewHash {
        &self.review_hash
    }
    pub fn effect_hash(&self) -> &[u8; 32] {
        &self.review.effect_hash
    }
    pub fn shielded_sighash(&self) -> &[u8; 32] {
        &self.review.shielded_sighash
    }
    pub fn review(&self) -> &SpendReview {
        &self.review
    }
    pub fn required_signatures(&self) -> &[SignatureLocation] {
        &self.review.required_signatures
    }
    pub fn verified_facts(&self) -> &VerifiedSpendFacts {
        &self.verified_facts
    }
    /// Whether the exact request is a version 7 transaction (ZIP 374 PCZT version 3).
    pub fn is_v7(&self) -> bool {
        v7::is_v3(&self.exact_pczt)
    }
    /// Own Quantum-Safe keys the inputs and outputs claim. Signing must prove every one from the
    /// seed before it signs.
    pub fn pq_own_key_claims(&self) -> &[crate::bonsai::PqOwnKeyClaim] {
        v7::claims(self)
    }
    pub(crate) fn canonical_review_bytes(&self) -> Result<Vec<u8>, SpendError> {
        let mut bytes = encode_review_protobuf(&self.review)?;
        Ok(std::mem::take(&mut *bytes))
    }
    #[cfg(test)]
    pub(crate) fn invalidate_review_hash_for_test(&mut self) {
        let mut bytes = *self.review_hash.as_bytes();
        bytes[0] ^= 1;
        self.review_hash = ReviewHash::new(bytes);
    }
    pub(crate) fn account_commitment(&self) -> vizor_vault_protocol::AccountCommitment {
        self.account_commitment
    }
}

impl From<pczt::roles::low_level_signer::OrchardParseError> for SpendError {
    fn from(_: pczt::roles::low_level_signer::OrchardParseError) -> Self {
        Self::Parse("invalid shielded signing bundle".to_owned())
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct RevalidationBinding<'a> {
    request_digest: RequestDigest,
    effect_hash: [u8; 32],
    sighash: [u8; 32],
    review_hash: ReviewHash,
    required: &'a [SignatureLocation],
    scope: SpendScope,
}

impl<'a> From<&'a ValidatedSpend> for RevalidationBinding<'a> {
    fn from(value: &'a ValidatedSpend) -> Self {
        Self {
            request_digest: value.request_digest,
            effect_hash: value.review.effect_hash,
            sighash: value.review.shielded_sighash,
            review_hash: value.review_hash,
            required: &value.review.required_signatures,
            scope: value.review.scope.clone(),
        }
    }
}

struct PoolAnalysis {
    pczt: Pczt,
    inputs: Vec<SpendInput>,
    outputs: Vec<SpendOutput>,
    required: Vec<SignatureLocation>,
    input_zat: u64,
    output_zat: u64,
    action_count: usize,
    required_input_dependencies: Vec<VerifiedShieldedInputFact>,
    verified_output_dependencies: Vec<VerifiedShieldedOutputFact>,
}

struct PoolSummary {
    pczt: Pczt,
    input_zat: u64,
    output_zat: u64,
    opaque_zero_output_count: u32,
    unqualified_sapling_padding: bool,
    action_count: usize,
}

// Both pools append in wire order. Reserve once instead of growing five
// independent arrays again when the second bundle is joined to the first.
struct PoolRows {
    inputs: Vec<SpendInput>,
    outputs: Vec<SpendOutput>,
    required: Vec<SignatureLocation>,
    required_input_dependencies: Vec<VerifiedShieldedInputFact>,
    verified_output_dependencies: Vec<VerifiedShieldedOutputFact>,
}

struct PoolReviewContext<'a> {
    rows: PoolRows,
    digests: &'a mut effects::SpendDigests,
    has_sapling_input: bool,
}

struct TransparentOutputAnalysis {
    review: Vec<SpendOutput>,
    facts: Vec<ReviewedTransparentOutput>,
}

trait SpendRequestView {
    fn request_id(&self) -> RequestId;
    fn network(&self) -> NetworkId;
    fn account_commitment(&self) -> vizor_vault_protocol::AccountCommitment;
    fn request_digest(&self) -> RequestDigest;
    fn pczt(&self) -> &[u8];
    fn validate_digest(&self) -> Result<(), SpendError>;
}

impl SpendRequestView for SigningRequest {
    fn request_id(&self) -> RequestId {
        self.request_id
    }
    fn network(&self) -> NetworkId {
        self.network
    }
    fn account_commitment(&self) -> vizor_vault_protocol::AccountCommitment {
        self.account_commitment
    }
    fn request_digest(&self) -> RequestDigest {
        self.request_digest
    }
    fn pczt(&self) -> &[u8] {
        self.pczt()
    }
    fn validate_digest(&self) -> Result<(), SpendError> {
        let expected = vizor_vault_protocol::compute_request_digest(
            self.request_id,
            self.network,
            self.account_commitment,
            self.pczt(),
        )
        .map_err(|e| SpendError::Protocol(e.to_string()))?;
        if self.request_digest != expected {
            return Err(SpendError::RequestDigestMismatch);
        }
        Ok(())
    }
}

/// The operation owner supplies the paired transparent context explicitly.
/// Ordinary callers cannot activate this authority. A unified native owner
/// must source both contexts from its selected process viewing identity and
/// apply its generation fence separately.
pub(crate) fn validate_spend_with_transparent_context(
    policy: SpendPolicy,
    request: &SigningRequest,
    account: &AccountContext,
    transparent: &TransparentAccountContext,
    scope: SpendScope,
    target: ValidationTarget,
    inspected: Option<bounded::Inspected<'_>>,
) -> Result<ValidatedSpend, SpendError> {
    validate_spend_request_with_transparent(
        policy,
        Cow::Borrowed(request),
        account,
        scope,
        Some(transparent),
        target,
        inspected,
    )
    .map_err(|error| match error {
        // Checks stop at the first problem, and to this account the owner's change
        // looks like an external payment without its address.
        SpendError::MissingData(_)
        | SpendError::InvalidCommitment(_)
        | SpendError::TransparentInput(_)
            if spends_foreign_note(request.pczt(), account) =>
        {
            SpendError::AccountMismatch
        }
        error => error,
    })
}

fn validate_spend_request_with_transparent(
    policy: SpendPolicy,
    request: Cow<'_, SigningRequest>,
    account: &AccountContext,
    scope: SpendScope,
    transparent_context: Option<&TransparentAccountContext>,
    target: ValidationTarget,
    inspected: Option<bounded::Inspected<'_>>,
) -> Result<ValidatedSpend, SpendError> {
    policy.validate()?;
    if request.network() != policy.network || account.network != policy.network {
        return Err(SpendError::NetworkMismatch);
    }
    if request.account_commitment() != account.account_commitment {
        return Err(SpendError::AccountMismatch);
    }
    request.validate_digest()?;
    if v7::is_v3(request.pczt()) {
        let transparent = transparent_context.ok_or(SpendError::WrongRequestProfile)?;
        if transparent.account_commitment() != account.account_commitment {
            return Err(SpendError::AccountMismatch);
        }
        let v7::V7Analysis {
            pczt,
            mut review,
            facts,
            pq_claims,
        } = v7::analyze(policy, request.as_ref(), account, transparent, scope)?;
        stabilize_review_size(&mut review, policy.max_review_protobuf_bytes)?;
        let review_hash = ReviewHash::new(hash_review(&review)?);
        return Ok(ValidatedSpend {
            response_pczt: None,
            resolved: (target == ValidationTarget::Revalidation)
                .then(|| RevalidatedTransaction::V7(Box::new(pczt))),
            policy,
            request_id: request.request_id(),
            account_commitment: request.account_commitment(),
            request_digest: request.request_digest(),
            exact_pczt: retain_pczt(request),
            review_hash,
            account: account.clone(),
            transparent_context: Some(transparent.clone()),
            review,
            verified_facts: facts,
            pq_claims,
        });
    }
    let inspected = match inspected {
        Some(checked) => checked,
        None => bounded::inspect(request.pczt(), policy.max_signer_pczt_bytes)
            .map_err(spend_preflight_error)?,
    };
    let mut pczt = inspected
        .payment(request.pczt(), policy.max_signer_pczt_bytes)
        .map_err(spend_preflight_error)?;
    validate_global(policy, &pczt)?;
    crate::validate_review_addresses(&pczt).map_err(|error| match error {
        crate::ReviewAddressInputError::ResourceLimit => SpendError::ResourceAddress,
        crate::ReviewAddressInputError::InvalidInput => {
            SpendError::InvalidAddress("invalid user address".to_owned())
        }
    })?;
    validate_shape_limits(policy, &pczt, &scope)?;
    if transparent_context.is_none() && !pczt.transparent().inputs().is_empty() {
        return Err(SpendError::UnsupportedInputPool);
    }
    let transparent_inputs = match transparent_context {
        Some(context) => {
            if context.account_commitment() != account.account_commitment {
                return Err(SpendError::AccountMismatch);
            }
            validate_transparent_inputs(
                policy.network,
                &pczt,
                context,
                policy.max_required_signatures,
            )?
        }
        None => Vec::new(),
    };

    let mut hints = [None; PROVISIONAL_MAX_ACTIONS_PER_POOL];
    let one_time_inputs = crate::one_time_spend::input_hints(&pczt, &mut hints)?;
    let orchard_memos = capture_memos(pczt.orchard());
    let ironwood_memos = capture_memos(pczt.ironwood());
    pczt.resolve_fields()
        .map_err(|e| SpendError::InvalidCommitment(format!("field resolution: {e}")))?;
    let (pczt, mut digests) = effects::SpendDigests::start(pczt, policy.consensus_branch)?;
    let sapling = sapling_spend::analyze(policy, pczt, account, digests.sighash())?;
    if sapling.input_zat != 0 {
        sapling_spend::require_payment_destinations(&sapling.pczt, account)?;
    }
    let capacity = sapling.pczt.orchard().actions().len() + sapling.pczt.ironwood().actions().len();
    let mut pool_context = PoolReviewContext {
        rows: PoolRows {
            inputs: Vec::with_capacity(capacity),
            outputs: Vec::with_capacity(
                capacity + sapling.outputs.len() + sapling.pczt.transparent().outputs().len(),
            ),
            required: Vec::with_capacity(
                capacity + sapling.required.len() + transparent_inputs.len(),
            ),
            required_input_dependencies: Vec::with_capacity(capacity),
            verified_output_dependencies: Vec::with_capacity(capacity),
        },
        digests: &mut digests,
        has_sapling_input: sapling.input_zat != 0,
    };

    let orchard = analyze_pool(
        policy,
        sapling.pczt,
        ReviewPool::Orchard,
        account,
        &orchard_memos,
        &[],
        &mut pool_context,
    )?;
    let ironwood = analyze_pool(
        policy,
        orchard.pczt,
        ReviewPool::Ironwood,
        account,
        &ironwood_memos,
        one_time_inputs,
        &mut pool_context,
    )?;
    let PoolRows {
        mut inputs,
        mut outputs,
        mut required,
        required_input_dependencies: mut dependency_inputs,
        verified_output_dependencies: mut dependency_outputs,
    } = pool_context.rows;
    let (effect_hash, sighash) = digests.finish()?;
    // Each Orchard Action records qualification independently. Finish both
    // pool analyses first so existing commitment/inflow refusals keep priority.
    if sapling.input_zat != 0
        && (orchard.unqualified_sapling_padding || ironwood.opaque_zero_output_count != 0)
    {
        return Err(SpendError::InvalidCommitment(
            "incomplete Sapling padding review".to_owned(),
        ));
    }
    let pczt = ironwood.pczt;

    let (pczt, transparent_output_analysis) =
        analyze_transparent_outputs(policy.network, pczt, transparent_context)?;
    let change_index_unusual = transparent_output_analysis
        .facts
        .iter()
        .any(transparent_change_index_unusual);
    if (orchard.input_zat != 0 || ironwood.input_zat != 0 || sapling.input_zat != 0)
        && transparent_output_analysis
            .review
            .iter()
            .any(|output| output.address_kind == AddressKind::Tex)
    {
        return Err(SpendError::UnsupportedShape("TEX transparent-only source"));
    }
    let transparent_actions = transparent_logical_actions(&pczt)?;

    let opaque_zero_outputs = [
        (ReviewPool::Orchard, orchard.opaque_zero_output_count),
        (ReviewPool::Ironwood, ironwood.opaque_zero_output_count),
    ]
    .into_iter()
    .filter_map(|(pool, count)| (count != 0).then_some(OpaqueZeroOutputCount { pool, count }))
    .collect();

    dependency_inputs.extend(sapling.required_input_dependencies);
    dependency_outputs.extend(sapling.verified_output_dependencies);

    inputs.extend(sapling.inputs);
    // Each pool has a small, hard-capped action count. Compare exact pairs
    // in place instead of allocating a tree for every transaction.
    if inputs.iter().enumerate().any(|(i, input)| {
        inputs[..i]
            .iter()
            .any(|prev| prev.pool == input.pool && prev.nullifier == input.nullifier)
    }) {
        return Err(SpendError::DuplicateInput);
    }
    outputs.extend(sapling.outputs);
    outputs.extend(transparent_output_analysis.review);
    required.extend(sapling.required);
    required.extend(transparent_inputs.iter().map(|input| SignatureLocation {
        pool: ReviewPool::Transparent,
        action_index: input.action_index,
    }));
    required.sort_by_key(|location| (location.pool as u8, location.action_index));
    if required.windows(2).any(|pair| pair[0] == pair[1]) {
        return Err(SpendError::DuplicateInput);
    }
    // The same counts as the structural check, now with every required
    // signature.
    let shape = raw_spend_shape(&pczt, required.len())?;
    policy.check_shape(&shape)?;
    let total_actions = shape.total_actions().ok_or(SpendError::ResourceActions)?;

    validate_sapling_sources(
        policy.consensus_branch.rules(),
        !pczt.sapling().outputs().is_empty(),
        &required,
        &inputs,
    )?;

    let transparent_output_zat = sum_outputs(&outputs, ReviewPool::Transparent)?;
    let transparent_input_zat = transparent_inputs
        .iter()
        .try_fold(0u64, |sum, input| sum.checked_add(input.value_zat))
        .ok_or(SpendError::Overflow)?;
    let total_input = orchard
        .input_zat
        .checked_add(ironwood.input_zat)
        .and_then(|value| value.checked_add(sapling.input_zat))
        .and_then(|value| value.checked_add(transparent_input_zat))
        .ok_or(SpendError::Overflow)?;
    let total_output = orchard
        .output_zat
        .checked_add(ironwood.output_zat)
        .and_then(|value| value.checked_add(sapling.output_zat))
        .and_then(|v| v.checked_add(transparent_output_zat))
        .ok_or(SpendError::Overflow)?;
    ensure_money(total_input)?;
    ensure_money(total_output)?;
    let fee_zat = total_input
        .checked_sub(total_output)
        .ok_or(SpendError::InvalidBalance)?;
    let conventional_fee_zat = conventional_fee(policy.consensus_branch.rules(), total_actions)?;
    let fee_overpay_zat = fee_zat.saturating_sub(conventional_fee_zat);

    let external_payment_zat = outputs
        .iter()
        .filter(|output| {
            matches!(
                output.role,
                OutputRole::ExternalPayment | OutputRole::OwnedExternalPayment
            )
        })
        .try_fold(0u64, |sum, output| sum.checked_add(output.amount_zat))
        .ok_or(SpendError::Overflow)?;
    let nonowned_payment_zat = outputs
        .iter()
        .filter(|output| output.role == OutputRole::ExternalPayment)
        .try_fold(0u64, |sum, output| sum.checked_add(output.amount_zat))
        .ok_or(SpendError::Overflow)?;
    let external_debit_zat = nonowned_payment_zat
        .checked_add(fee_zat)
        .ok_or(SpendError::Overflow)?;

    let required_signature_count = required.len() as u32;

    let global = pczt.global();
    let mut review = SpendReview {
        schema_version: SPEND_REVIEW_SCHEMA_VERSION,
        request_id: *request.request_id().as_bytes(),
        request_digest: *request.request_digest().as_bytes(),
        network: policy.network.into(),
        account_commitment: *request.account_commitment().as_bytes(),
        transaction_version: *global.tx_version(),
        consensus_branch_id: policy.consensus_branch.raw(),
        expiry_height: *global.expiry_height(),
        scope,
        effect_hash,
        shielded_sighash: sighash,
        inputs,
        transparent_inputs,
        quantum_safe_inputs: Vec::new(),
        outputs,
        opaque_zero_outputs,
        pool_balances: vec![
            pool_balance(ReviewPool::Orchard, orchard.input_zat, orchard.output_zat),
            pool_balance(
                ReviewPool::Ironwood,
                ironwood.input_zat,
                ironwood.output_zat,
            ),
            pool_balance(
                ReviewPool::Transparent,
                transparent_input_zat,
                transparent_output_zat,
            ),
        ],
        fee_zat,
        conventional_fee_zat,
        fee_overpay_zat,
        change_index_unusual,
        external_payment_zat,
        external_debit_zat,
        required_signatures: required,
        action_counts: vec![
            ActionCount {
                pool: ReviewPool::Transparent,
                actions: transparent_actions as u32,
            },
            ActionCount {
                pool: ReviewPool::Orchard,
                actions: orchard.action_count as u32,
            },
            ActionCount {
                pool: ReviewPool::Ironwood,
                actions: ironwood.action_count as u32,
            },
        ],
        resource_usage: ResourceUsage {
            signer_pczt_bytes: request
                .pczt()
                .len()
                .try_into()
                .map_err(|_| SpendError::ResourceBytes("length does not fit u32".to_owned()))?,
            total_actions: total_actions as u32,
            required_signatures: required_signature_count,
            review_protobuf_bytes: 0,
        },
    };
    // Preserve every ordinary review byte when no Sapling bundle is present.
    if sapling.action_count != 0 {
        review.pool_balances.push(pool_balance(
            ReviewPool::Sapling,
            sapling.input_zat,
            sapling.output_zat,
        ));
        review.action_counts.push(ActionCount {
            pool: ReviewPool::Sapling,
            actions: sapling.action_count as u32,
        });
    }
    stabilize_review_size(&mut review, policy.max_review_protobuf_bytes)?;
    let review_hash = ReviewHash::new(hash_review(&review)?);

    let verified_facts = VerifiedSpendFacts {
        effect_hash,
        shielded_sighash: sighash,
        shielded_inputs: dependency_inputs,
        shielded_outputs: dependency_outputs,
        transparent_inputs: review.transparent_inputs.clone(),
        transparent_outputs: transparent_output_analysis.facts,
    };

    let (resolved, response_pczt) = match target {
        ValidationTarget::Review => (None, None),
        ValidationTarget::Response => (None, Some(Box::new(pczt))),
        ValidationTarget::Revalidation => {
            (Some(RevalidatedTransaction::Legacy(Box::new(pczt))), None)
        }
    };
    Ok(ValidatedSpend {
        resolved,
        response_pczt,
        policy,
        request_id: request.request_id(),
        account_commitment: request.account_commitment(),
        request_digest: request.request_digest(),
        exact_pczt: retain_pczt(request),
        review_hash,
        account: account.clone(),
        transparent_context: transparent_context.cloned(),
        review,
        verified_facts,
        pq_claims: Vec::new(),
    })
}

fn retain_pczt(request: Cow<'_, SigningRequest>) -> Zeroizing<Vec<u8>> {
    Zeroizing::new(match request {
        Cow::Borrowed(request) => request.pczt().to_vec(),
        Cow::Owned(request) => request.into_pczt(),
    })
}

fn revalidate_validated_spend(mut validated: ValidatedSpend) -> Result<ValidatedSpend, SpendError> {
    if ReviewHash::new(hash_review(&validated.review)?) != validated.review_hash {
        return Err(SpendError::ReviewBinding);
    }
    let request = SigningRequest::new(
        validated.request_id,
        validated.policy.network,
        validated.account_commitment,
        std::mem::take(&mut *validated.exact_pczt),
    )
    .map_err(|e| SpendError::Protocol(e.to_string()))?;
    let expected = RevalidationBinding::from(&validated);
    let fresh = validate_spend_request_with_transparent(
        validated.policy,
        Cow::Owned(request),
        &validated.account,
        validated.review.scope.clone(),
        validated.transparent_context.as_ref(),
        ValidationTarget::Revalidation,
        None,
    )?;
    if RevalidationBinding::from(&fresh) != expected {
        return Err(SpendError::ReviewBinding);
    }

    Ok(fresh)
}

// Mirror ZIP 219's wallet creation rule per transaction, including padded
// Sapling outputs. Every transparent input and real shielded spend requires
// authorization here. Check the analyzed inputs too: absence from the signature
// list alone is not evidence of a ZIP 318 receiving dummy.
fn validate_sapling_sources(
    branch: crate::SupportedConsensusBranch,
    has_sapling_outputs: bool,
    required: &[SignatureLocation],
    shielded_inputs: &[SpendInput],
) -> Result<(), SpendError> {
    let require_sapling_sources = match branch {
        crate::SupportedConsensusBranch::Nu6_3 | crate::SupportedConsensusBranch::Nu7 => false,
        crate::SupportedConsensusBranch::Nu8 | crate::SupportedConsensusBranch::Nu9 => {
            has_sapling_outputs
        }
    };
    if !require_sapling_sources {
        return Ok(());
    }
    if required
        .iter()
        .any(|location| location.pool != ReviewPool::Sapling)
        || shielded_inputs.iter().any(|input| {
            input.pool != ReviewPool::Sapling
                && !(input.pool == ReviewPool::Ironwood
                    && input.authorization == InputAuthorization::PreauthorizedDummy
                    && input.value_zat == 0)
        })
    {
        return Err(SpendError::UnsupportedSapling);
    }
    Ok(())
}

fn validate_global(policy: SpendPolicy, pczt: &Pczt) -> Result<(), SpendError> {
    validate_global_fields(policy, pczt.global())
}

fn validate_global_fields(
    policy: SpendPolicy,
    global: &pczt::common::Global,
) -> Result<(), SpendError> {
    let version_ok = match *global.tx_version() {
        V5_TX_VERSION => *global.version_group_id() == V5_VERSION_GROUP_ID,
        V6_TX_VERSION => *global.version_group_id() == V6_VERSION_GROUP_ID,
        _ => false,
    };
    if !version_ok {
        return Err(SpendError::UnsupportedTransactionVersion);
    }
    if policy.consensus_branch.rules() == crate::SupportedConsensusBranch::Nu9
        || *global.consensus_branch_id() != policy.consensus_branch.raw()
    {
        return Err(SpendError::UnsupportedConsensusBranch);
    }
    let wire = decode_global(global).map_err(|e| SpendError::Parse(e.to_string()))?;
    if wire.coin_type != coin_type(policy.network) {
        return Err(SpendError::NetworkMismatch);
    }
    policy
        .consensus_branch
        .rules()
        .validate_expiry(policy.network, *global.expiry_height())
        .map_err(|error| match error {
            crate::Error::ExpiryOutOfRange => SpendError::ExpiryOutOfRange,
            _ => SpendError::ConsensusBranchExpiry,
        })?;
    if wire.fallback_lock_time != Some(0) {
        return Err(SpendError::UnsupportedShape("fallback lock time"));
    }
    if wire.tx_modifiable != 0
        || global.inputs_modifiable()
        || global.outputs_modifiable()
        || global.shielded_modifiable()
        || global.has_sighash_single()
    {
        return Err(SpendError::Modifiable);
    }
    Ok(())
}

fn validate_shape_limits(
    policy: SpendPolicy,
    pczt: &Pczt,
    _scope: &SpendScope,
) -> Result<(), SpendError> {
    // Before analysis only transparent inputs are known to need signatures;
    // the member check after analysis counts every required signature.
    let transparent_inputs = pczt.transparent().inputs().len();
    policy.check_shape(&raw_spend_shape(pczt, transparent_inputs)?)
}

/// The counts of `pczt` with `required_signatures` from the caller.
fn raw_spend_shape(pczt: &Pczt, required_signatures: usize) -> Result<SpendShape, SpendError> {
    Ok(SpendShape {
        orchard_actions: pczt.orchard().actions().len(),
        ironwood_actions: pczt.ironwood().actions().len(),
        sapling_spends: pczt.sapling().spends().len(),
        sapling_outputs: pczt.sapling().outputs().len(),
        transparent_inputs: pczt.transparent().inputs().len(),
        transparent_outputs: pczt.transparent().outputs().len(),
        transparent_actions: transparent_logical_actions(pczt)?,
        required_signatures,
        ..SpendShape::default()
    })
}

fn compact_size_len(value: usize) -> usize {
    match value {
        0..=252 => 1,
        253..=0xffff => 3,
        0x1_0000..=0xffff_ffff => 5,
        _ => 9,
    }
}

fn transparent_logical_actions(pczt: &Pczt) -> Result<usize, SpendError> {
    let serialized_output_bytes =
        pczt.transparent()
            .outputs()
            .iter()
            .try_fold(0usize, |total, output| {
                let script_len = output.script_pubkey().len();
                total
                    .checked_add(8)
                    .and_then(|value| value.checked_add(compact_size_len(script_len)))
                    .and_then(|value| value.checked_add(script_len))
                    .ok_or(SpendError::Overflow)
            })?;
    // The operation profile admits only standard P2PKH inputs. ZIP-317 takes
    // the larger transparent input/output action count, including shielding
    // transactions with no transparent outputs.
    Ok(pczt
        .transparent()
        .inputs()
        .len()
        .max(serialized_output_bytes.div_ceil(P2PKH_STANDARD_OUTPUT_SIZE)))
}

/// Derived comparison only; the caller supplies verified transaction facts.
/// A u32 action count times the fixed marginal fee always fits u64.
pub fn zip317_rev0_fee(logical_actions: u32) -> u64 {
    u64::from(logical_actions.max(ZIP317_REV0_GRACE_ACTIONS)) * ZIP317_REV0_MARGINAL_FEE_ZAT
}

/// Presentation warning only; this predicate never refuses a balanced spend.
pub fn fee_above_zip317_rev0(fee_zat: u64, logical_actions: u32) -> bool {
    fee_zat > zip317_rev0_fee(logical_actions)
}

fn conventional_fee(
    branch: crate::SupportedConsensusBranch,
    logical_actions: usize,
) -> Result<u64, SpendError> {
    marginal_fee(branch)
        .checked_mul(logical_actions.max(ZIP317_REV0_GRACE_ACTIONS as usize) as u64)
        .ok_or(SpendError::Overflow)
}

fn validate_pool_balance(
    pool: ReviewPool,
    input_zat: u64,
    output_zat: u64,
    declared: Option<(u64, bool)>,
) -> Result<(), SpendError> {
    let expected_net = i128::from(input_zat) - i128::from(output_zat);
    let (magnitude, negative) = declared.ok_or(SpendError::InvalidBalance)?;
    let declared_net = if negative {
        -i128::from(magnitude)
    } else {
        i128::from(magnitude)
    };
    if declared_net != expected_net {
        return Err(SpendError::InvalidBalance);
    }
    if pool == ReviewPool::Orchard {
        require_no_orchard_inflow(input_zat, output_zat)?;
    }
    Ok(())
}

/// ZIP 2006 applies to Orchard independently of the transaction's funding pool.
/// Call only with complete commitment-checked pool totals, before approval.
fn require_no_orchard_inflow(input_zat: u64, output_zat: u64) -> Result<(), SpendError> {
    if output_zat > input_zat {
        Err(SpendError::OrchardInflow)
    } else {
        Ok(())
    }
}

fn classify_address_kind(network: NetworkId, address: &str) -> Result<AddressKind, &'static str> {
    match ZcashAddress::decode(&network_params(network), address).ok_or("invalid address")? {
        ZcashAddress::Unified(_) => Ok(AddressKind::Unified),
        ZcashAddress::Sapling(_) => Ok(AddressKind::Sapling),
        ZcashAddress::Transparent(_) => Ok(AddressKind::Transparent),
        ZcashAddress::Tex(_) => Ok(AddressKind::Tex),
    }
}

fn pool_balance(pool: ReviewPool, input_zat: u64, output_zat: u64) -> PoolBalance {
    PoolBalance {
        pool,
        input_zat,
        output_zat,
        net_zat: i128::from(input_zat) - i128::from(output_zat),
    }
}

fn ensure_money(value: u64) -> Result<(), SpendError> {
    if value <= MAX_MONEY {
        Ok(())
    } else {
        Err(SpendError::InvalidBalance)
    }
}

fn sum_outputs(outputs: &[SpendOutput], pool: ReviewPool) -> Result<u64, SpendError> {
    outputs
        .iter()
        .filter(|output| output.pool == pool)
        .try_fold(0u64, |sum, output| sum.checked_add(output.amount_zat))
        .ok_or(SpendError::Overflow)
}

/// What a request leaves out that Vault needs to review and sign it.
#[derive(Clone, Copy, Debug, Error, PartialEq, Eq)]
pub enum MissingData {
    /// The address the user entered for a payment to someone else.
    #[error("a recipient address")]
    RecipientAddress,
    /// The readable memo of a shielded output. A PCZT that was not reduced to its
    /// signer view carries only the encrypted memo.
    #[error("a readable memo")]
    Memo,
    /// The key path of a transparent input. Exactly one is required.
    #[error("the key path of a transparent input")]
    KeyPath,
    /// A field that describes a spent note.
    #[error("spent note data")]
    NoteData,
}

#[derive(Debug, Error, PartialEq, Eq)]
pub enum SpendError {
    #[error("the request contains a memo that cannot be reviewed")]
    UnreviewableMemo,
    #[error("transparent input or ownership validation failed: {0}")]
    TransparentInput(String),
    #[error("invalid policy field: {0}")]
    InvalidPolicy(&'static str),
    #[error("signer PCZT exceeds the byte budget: {0}")]
    ResourceBytes(String),
    #[error("signer PCZT exceeds the collection allocation budget")]
    ResourceCollections,
    #[error("transaction exceeds the action budget")]
    ResourceActions,
    #[error("transaction exceeds the signature budget")]
    ResourceSignatures,
    #[error("transaction exceeds the bounded review-item budget")]
    ResourceReviewItems,
    #[error("canonical review exceeds the byte budget")]
    ResourceReviewBytes,
    #[error("review address exceeds the byte limit")]
    ResourceAddress,
    #[error("unsupported input pool")]
    UnsupportedInputPool,
    #[error("Sapling spends and outputs are not supported")]
    UnsupportedSapling,
    #[error("Sapling outputs must stay in this wallet")]
    SaplingExternalRecipient,
    #[error("Sapling transactions do not support zero transparent outputs")]
    SaplingTransparentOutput,
    #[error("new Sapling funds are not allowed")]
    SaplingNewFunds,
    #[error("Transactions cannot increase the Orchard pool")]
    OrchardInflow,
    #[error("duplicate shielded input")]
    DuplicateInput,
    #[error("unsupported transaction version")]
    UnsupportedTransactionVersion,
    #[error("unsupported consensus branch")]
    UnsupportedConsensusBranch,
    #[error("transaction expires before its network upgrade can activate")]
    ConsensusBranchExpiry,
    #[error("transaction expiry height is zero or above the node maximum")]
    ExpiryOutOfRange,
    #[error("network mismatch")]
    NetworkMismatch,
    /// The request is for another account, or uses its funds or keys.
    #[error("account mismatch")]
    AccountMismatch,
    #[error("the request leaves out {0}")]
    MissingData(MissingData),
    #[error("request digest mismatch")]
    RequestDigestMismatch,
    #[error("transaction remains modifiable")]
    Modifiable,
    #[error("unsupported transaction shape: {0}")]
    UnsupportedShape(&'static str),
    #[error("PCZT parse failed: {0}")]
    Parse(String),
    #[error("commitment verification failed: {0}")]
    InvalidCommitment(String),
    #[error("address verification failed: {0}")]
    InvalidAddress(String),
    #[error("invalid transaction balance")]
    InvalidBalance,
    #[error("integer overflow")]
    Overflow,
    #[error("review binding changed")]
    ReviewBinding,
    #[error("signing function does not match the request profile")]
    WrongRequestProfile,
    #[error("seed does not match the paired account")]
    SeedMismatch,
    #[error("signature generation failed: {0}")]
    Signing(String),
    #[error("signature missing at {pool:?} action {action_index}")]
    MissingSignature { pool: ReviewPool, action_index: u32 },
    #[error("review encoding failed: {0}")]
    ReviewEncoding(String),
    #[error("protocol error: {0}")]
    Protocol(String),
}

impl SpendError {
    pub fn is_resource(&self) -> bool {
        matches!(
            self,
            SpendError::ResourceBytes(_)
                | SpendError::ResourceCollections
                | SpendError::ResourceActions
                | SpendError::ResourceSignatures
                | SpendError::ResourceReviewItems
                | SpendError::ResourceReviewBytes
                | SpendError::ResourceAddress
        )
    }
}

impl From<TransparentInputError> for SpendError {
    fn from(error: TransparentInputError) -> Self {
        match error {
            TransparentInputError::DerivationCount(_) => Self::MissingData(MissingData::KeyPath),
            TransparentInputError::AccountMismatch
            | TransparentInputError::InvalidDerivation(_)
            | TransparentInputError::PubkeyMismatch(_)
            | TransparentInputError::ScriptMismatch(_)
            | TransparentInputError::InvalidOutputDerivation(_)
            | TransparentInputError::OutputPubkeyMismatch(_)
            | TransparentInputError::OutputScriptMismatch(_) => Self::AccountMismatch,
            TransparentInputError::SeedMismatch => Self::SeedMismatch,
            TransparentInputError::ReviewBinding => Self::ReviewBinding,
            error => Self::TransparentInput(error.to_string()),
        }
    }
}

/// Why a spend is not one this account can sign: the request leaves out part of the
/// note, or the note is not this account's.
fn unowned_spend(error: &VerifyError) -> SpendError {
    match error {
        VerifyError::MissingFullViewingKey
        | VerifyError::MissingRandomSeed
        | VerifyError::MissingRecipient
        | VerifyError::MissingRho
        | VerifyError::MissingSpendAuthRandomizer
        | VerifyError::MissingValue => SpendError::MissingData(MissingData::NoteData),
        _ => SpendError::AccountMismatch,
    }
}

#[cfg(test)]
pub(crate) fn validate_fixture_member(
    policy: SpendPolicy,
    request: &SigningRequest,
    account: &AccountContext,
    scope: SpendScope,
) -> Result<ValidatedSpend, SpendError> {
    let transparent = TransparentAccountContext::new(
        account,
        account.account_index().value(),
        account.fixture_seed_fingerprint.ok_or_else(|| {
            SpendError::TransparentInput("fixture requires a complete account export".to_owned())
        })?,
        account.transparent_account_pubkey(),
    )
    .map_err(|e| SpendError::TransparentInput(e.to_string()))?;
    validate_spend_with_transparent_context(
        policy,
        request,
        account,
        &transparent,
        scope,
        ValidationTarget::Review,
        None,
    )
}

#[cfg(test)]
mod tests;
