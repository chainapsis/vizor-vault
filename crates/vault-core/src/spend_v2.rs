//! Versioned validation and signing for a single Vizor-produced transaction.
//!
//! This module deliberately accepts no host-authored review summary. Every review
//! field and required signature location is derived from the immutable PCZT and
//! the paired account viewing keys.

use orchard::{
    Note,
    keys::{Scope, SpendAuthorizingKey},
    note::ExtractedNoteCommitment,
    value::{NoteValue, Sign},
};
use pczt::{
    Pczt,
    orchard::EncCiphertext,
    roles::{
        signer::{Signer, SpendAuthSignature},
        verifier::Verifier,
    },
};
use sha2::{Digest as _, Sha256};
use std::collections::BTreeSet;
use thiserror::Error;
use zcash_keys::address::Address as ZcashAddress;
use zcash_primitives::transaction::fees::zip317::P2PKH_STANDARD_OUTPUT_SIZE;
use zcash_protocol::{
    constants::{V5_TX_VERSION, V5_VERSION_GROUP_ID, V6_TX_VERSION, V6_VERSION_GROUP_ID},
    value::MAX_MONEY,
};

use crate::transparent_inputs::{
    ReviewedTransparentInput, ReviewedTransparentOutput, TransparentAccountContext,
    TransparentOutputClassification, classify_transparent_outputs, sign_transparent_inputs,
    validate_transparent_inputs, verify_transparent_input_signature,
};
#[cfg(feature = "native-vault")]
use crate::transparent_inputs::{TransparentChildId, sign_transparent_inputs_prepared};
use crate::verified_facts::{
    VerifiedShieldedInputFactV2, VerifiedShieldedOutputFactV2, VerifiedSpendFactsV2,
};
use crate::{
    AccountContext, MemoKind, ReviewNetwork, bounded, classify_memo, coin_type, custom,
    decode_global, derive_matching_spending_key, network_params, orchard_only_address, pczt_verify,
    transaction_effect_hash,
};
use vault_protocol::{
    ActionSignature, NetworkId, PoolId, RequestDigest, RequestId, ReviewHash, SigningRequest,
    SigningResponse,
};
use zcash_script::script::Evaluable;
use zeroize::Zeroizing;

#[path = "spend_v2/sapling.rs"]
mod sapling_spend;
pub(crate) use sapling_spend::SaplingKeyScope;

pub const SPEND_REVIEW_SCHEMA_VERSION: u8 = 2;
pub const PROVISIONAL_MAX_SIGNER_PCZT_BYTES: usize = 64 * 1024;
pub const PROVISIONAL_MAX_ACTIONS_PER_POOL: usize = 64;
pub const PROVISIONAL_MAX_TOTAL_ACTIONS: usize = 128;
pub const PROVISIONAL_MAX_REQUIRED_SIGNATURES: usize = 64;
pub const PROVISIONAL_MAX_REVIEW_ITEMS: usize = 128;
pub const PROVISIONAL_MAX_REVIEW_CBOR_BYTES: usize = 64 * 1024;
/// Fixed ZIP-317 revision-0 comparison baseline, not a signing fee limit.
pub const ZIP317_REV0_MARGINAL_FEE_ZAT: u64 = 5_000;
const ZIP317_REV0_GRACE_ACTIONS: u32 = 2;
/// Display-only recovery warning boundary for terminal transparent change.
///
/// This is not an address admission limit. The highest non-hardened index
/// remains valid and signable; values strictly greater than this boundary are
/// surfaced to the user because an ordinary restore may not scan that far.
pub const TRANSPARENT_CHANGE_INDEX_WARNING_THRESHOLD: u32 = 1_000;
/// Host-side proof/finalization budget. It is intentionally separate from the compact
/// signer PCZT budget: frozen valid proven PCZTs are already larger than 64 KiB.
/// This is a conservative PoC allocation guard, not a measured phone capability.
pub const PROVISIONAL_MAX_ONLINE_PROVEN_PCZT_BYTES: usize = 128 * 1024;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct OnlineProverPolicyV2 {
    pub max_proven_pczt_bytes: usize,
}

impl OnlineProverPolicyV2 {
    pub const fn provisional() -> Self {
        Self {
            max_proven_pczt_bytes: PROVISIONAL_MAX_ONLINE_PROVEN_PCZT_BYTES,
        }
    }

    pub fn validate_proven_pczt_size(self, bytes: usize) -> Result<(), SpendError> {
        if self.max_proven_pczt_bytes == 0
            || self.max_proven_pczt_bytes > PROVISIONAL_MAX_ONLINE_PROVEN_PCZT_BYTES
        {
            return Err(SpendError::InvalidPolicy("max_proven_pczt_bytes"));
        }
        if bytes > self.max_proven_pczt_bytes {
            return Err(SpendError::OnlineProvenResourceBytes);
        }
        Ok(())
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SpendPolicyV2 {
    pub network: NetworkId,
    pub consensus_branch: crate::SupportedConsensusBranch,
    pub max_signer_pczt_bytes: usize,
    pub max_actions_per_pool: usize,
    pub max_total_actions: usize,
    pub max_required_signatures: usize,
    pub max_review_items: usize,
    pub max_review_cbor_bytes: usize,
    allow_dependent: bool,
}

impl SpendPolicyV2 {
    /// Exact NU6.3 bounds; this helper does not choose the current chain era.
    pub fn provisional(network: NetworkId) -> Self {
        Self::provisional_exact(network, crate::SupportedConsensusBranch::Nu6_3)
    }

    pub fn provisional_exact(
        network: NetworkId,
        consensus_branch: crate::SupportedConsensusBranch,
    ) -> Self {
        Self {
            network,
            consensus_branch,
            max_signer_pczt_bytes: PROVISIONAL_MAX_SIGNER_PCZT_BYTES,
            max_actions_per_pool: PROVISIONAL_MAX_ACTIONS_PER_POOL,
            max_total_actions: PROVISIONAL_MAX_TOTAL_ACTIONS,
            max_required_signatures: PROVISIONAL_MAX_REQUIRED_SIGNATURES,
            max_review_items: PROVISIONAL_MAX_REVIEW_ITEMS,
            max_review_cbor_bytes: PROVISIONAL_MAX_REVIEW_CBOR_BYTES,
            allow_dependent: false,
        }
    }

    #[cfg(any(test, feature = "test-authorization"))]
    #[allow(dead_code)] // Used by unit tests; never available without the test feature.
    fn with_test_dependent_authority(mut self) -> Self {
        self.allow_dependent = true;
        self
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
        if self.max_review_cbor_bytes == 0
            || self.max_review_cbor_bytes > PROVISIONAL_MAX_REVIEW_CBOR_BYTES
        {
            return Err(SpendError::InvalidPolicy("max_review_cbor_bytes"));
        }
        Ok(())
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SpendScopeV2 {
    Single,
    Dependent(ApprovedDependentScopeV2),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DependentSpendPlanV2 {
    pub operation_id: [u8; 32],
    pub parent_effect_hashes: Vec<[u8; 32]>,
    pub stage_index: u32,
    pub part_index: u32,
    pub scheduled_height: u32,
    pub target_height: u32,
    pub approved_effect_hash: [u8; 32],
    pub approved_sighash: [u8; 32],
    pub allowed_anchor_updates: Vec<DeferredAnchorUpdateV2>,
}

/// A dependent plan accepted from the trusted native coordinator.
///
/// Its fields cannot be constructed or deserialized as an approval. The current
/// production policy still rejects this scope until the native approval-record
/// store is integrated.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ApprovedDependentScopeV2 {
    plan: DependentSpendPlanV2,
    approval_record_digest: [u8; 32],
}

impl ApprovedDependentScopeV2 {
    #[allow(dead_code)] // Root-owned native coordinator will call this after record verification.
    pub(crate) fn from_trusted_record(
        plan: DependentSpendPlanV2,
        approval_record_digest: [u8; 32],
    ) -> Result<Self, SpendError> {
        if approval_record_digest == [0; 32] {
            return Err(SpendError::MissingDependentAuthority);
        }
        Ok(Self {
            plan,
            approval_record_digest,
        })
    }

    fn plan(&self) -> &DependentSpendPlanV2 {
        &self.plan
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DeferredAnchorUpdateV2 {
    pub pool: ReviewPoolV2,
    pub action_index: u32,
    pub nullifier: [u8; 32],
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReviewPoolV2 {
    Transparent,
    Sapling,
    Orchard,
    Ironwood,
}

impl ReviewPoolV2 {
    fn signature_pool(self) -> Option<PoolId> {
        match self {
            Self::Orchard => Some(PoolId::Orchard),
            Self::Ironwood => Some(PoolId::Ironwood),
            Self::Transparent => Some(PoolId::Transparent),
            Self::Sapling => Some(PoolId::Sapling),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InputAuthorizationV2 {
    Required,
    PreauthorizedDummy,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum OutputRoleV2 {
    ExternalPayment,
    OwnedExternalPayment,
    OwnedInternal,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AddressKindV2 {
    Unified,
    Sapling,
    Transparent,
    Tex,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReceiverKindV2 {
    Transparent,
    Sapling,
    Orchard,
}

/// Verified address derivation domain; refund does not assert economic provenance.
#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AddressSourceV2 {
    Standard,
    OneTime,
    Refund,
}

impl AddressSourceV2 {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Standard => "standard",
            Self::OneTime => "one_time",
            Self::Refund => "refund",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SpendInputV2 {
    pub pool: ReviewPoolV2,
    pub action_index: u32,
    pub value_zat: u64,
    pub nullifier: [u8; 32],
    pub randomized_key: [u8; 32],
    pub authorization: InputAuthorizationV2,
    pub address_source: AddressSourceV2,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SpendOutputV2 {
    pub pool: ReviewPoolV2,
    pub action_index: u32,
    pub role: OutputRoleV2,
    pub address_kind: AddressKindV2,
    pub receiver_kind: ReceiverKindV2,
    pub address: String,
    pub receiver: Vec<u8>,
    pub amount_zat: u64,
    pub memo: Option<Vec<u8>>,
    pub memo_kind: SpendMemoKindV2,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SpendMemoKindV2 {
    None,
    Empty,
    Text,
    Arbitrary,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PoolBalanceV2 {
    pub pool: ReviewPoolV2,
    pub input_zat: u64,
    pub output_zat: u64,
    pub net_zat: i128,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ActionCountV2 {
    pub pool: ReviewPoolV2,
    pub actions: u32,
}

/// Count of admitted zero-value shielded outputs whose optional address and
/// memo facts were not both available for a truthful typed review row.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct OpaqueZeroOutputCountV2 {
    pub pool: ReviewPoolV2,
    pub count: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ResourceUsageV2 {
    pub signer_pczt_bytes: u32,
    pub total_actions: u32,
    pub required_signatures: u32,
    pub review_cbor_bytes: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SpendReviewV2 {
    pub schema_version: u8,
    pub request_id: [u8; 32],
    pub request_digest: [u8; 32],
    pub network: ReviewNetwork,
    pub account_commitment: [u8; 32],
    pub transaction_version: u32,
    pub consensus_branch_id: u32,
    pub expiry_height: u32,
    pub scope: SpendScopeV2,
    pub effect_hash: [u8; 32],
    pub shielded_sighash: [u8; 32],
    pub inputs: Vec<SpendInputV2>,
    /// Outpoints and per-input sighashes are distinct from shielded nullifiers.
    /// Present only in the separately authorized schema-3 operation profile.
    pub transparent_inputs: Vec<ReviewedTransparentInput>,
    pub outputs: Vec<SpendOutputV2>,
    pub opaque_zero_outputs: Vec<OpaqueZeroOutputCountV2>,
    pub pool_balances: Vec<PoolBalanceV2>,
    pub fee_zat: u64,
    pub conventional_fee_zat: u64,
    pub fee_overpay_zat: u64,
    /// Rust-verified transaction-local Internal-scope change index warning.
    ///
    /// A signing-round aggregate may clear this member fact when the output is
    /// consumed by any verified manifest edge, including a later round.
    pub change_index_unusual: bool,
    pub external_payment_zat: u64,
    pub external_debit_zat: u64,
    pub required_signatures: Vec<SignatureLocationV2>,
    pub action_counts: Vec<ActionCountV2>,
    pub resource_usage: ResourceUsageV2,
}

impl SpendReviewV2 {
    pub fn fee_above_standard(&self) -> bool {
        fee_above_zip317_rev0(self.fee_zat, self.resource_usage.total_actions)
    }
}

pub(crate) fn transparent_change_index_unusual_at(
    output: &ReviewedTransparentOutput,
    threshold: u32,
) -> bool {
    matches!(
        output.classification,
        TransparentOutputClassification::VerifiedChange {
            scope: crate::transparent_inputs::TransparentInputScope::Internal,
            child_index,
            ..
        } if child_index > threshold
    )
}

pub(crate) fn transparent_change_index_unusual(output: &ReviewedTransparentOutput) -> bool {
    transparent_change_index_unusual_at(output, TRANSPARENT_CHANGE_INDEX_WARNING_THRESHOLD)
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SignatureLocationV2 {
    pub pool: ReviewPoolV2,
    pub action_index: u32,
}

pub struct ValidatedSpendV2 {
    exact_pczt: Zeroizing<Vec<u8>>,
    policy: SpendPolicyV2,
    request_id: RequestId,
    account_commitment: vault_protocol::AccountCommitment,
    request_digest: RequestDigest,
    review_hash: ReviewHash,
    account: AccountContext,
    transparent_context: Option<TransparentAccountContext>,
    review: SpendReviewV2,
    verified_facts: VerifiedSpendFactsV2,
}

/// An exact kind-2 request that passed every account-independent bound and
/// structural check. It carries no signing or ownership authority.
pub struct PreflightedSpendV2 {
    policy: SpendPolicyV2,
    request: SigningRequest,
}

impl PreflightedSpendV2 {
    pub fn request_id(&self) -> &RequestId {
        &self.request.request_id
    }

    pub fn request_digest(&self) -> &RequestDigest {
        &self.request.request_digest
    }

    pub fn network(&self) -> NetworkId {
        self.request.network
    }

    pub fn account_commitment(&self) -> vault_protocol::AccountCommitment {
        self.request.account_commitment
    }

    /// Adds authenticated private account context and performs the complete
    /// ownership, commitment, fee, effect and signature-set validation.
    pub fn validate(self, account: &AccountContext) -> Result<ValidatedSpendV2, SpendError> {
        validate_spend_v2(self.policy, &self.request, account, SpendScopeV2::Single)
    }
}

/// Performs the bounded, keyless admission used while the camera is active.
/// The complete validator is deliberately deferred until the camera has been
/// stopped and protected account material has been freshly retrieved.
pub fn preflight_spend_v2(
    policy: SpendPolicyV2,
    request: SigningRequest,
) -> Result<PreflightedSpendV2, SpendError> {
    policy.validate()?;
    if request.network != policy.network {
        return Err(SpendError::NetworkMismatch);
    }
    let expected_digest = vault_protocol::compute_request_digest(
        request.request_id,
        request.network,
        request.account_commitment,
        request.pczt(),
    )
    .map_err(|e| SpendError::Protocol(e.to_string()))?;
    if request.request_digest != expected_digest {
        return Err(SpendError::RequestDigestMismatch);
    }
    preflight_spend_bytes(policy, request.pczt())?;
    Ok(PreflightedSpendV2 { policy, request })
}

fn preflight_spend_bytes(policy: SpendPolicyV2, bytes: &[u8]) -> Result<(), SpendError> {
    preflight_spend_bytes_with_transparent(policy, bytes, false)
}

fn preflight_spend_bytes_with_transparent(
    policy: SpendPolicyV2,
    bytes: &[u8],
    allow_transparent: bool,
) -> Result<(), SpendError> {
    bounded::preflight_spend(bytes, policy.max_signer_pczt_bytes).map_err(spend_preflight_error)?;
    let pczt = Pczt::parse(bytes).map_err(|e| SpendError::Parse(format!("{e:?}")))?;
    validate_global(policy, &pczt)?;
    validate_shape_limits(policy, &pczt, &SpendScopeV2::Single)?;
    if !allow_transparent && !pczt.transparent().inputs().is_empty() {
        return Err(SpendError::UnsupportedInputPool);
    }
    let sapling_actions = pczt
        .sapling()
        .spends()
        .len()
        .max(pczt.sapling().outputs().len());
    let transparent_actions = transparent_logical_actions(&pczt)?;
    let total_actions = pczt
        .orchard()
        .actions()
        .len()
        .checked_add(pczt.ironwood().actions().len())
        .and_then(|value| value.checked_add(transparent_actions))
        .and_then(|value| value.checked_add(sapling_actions))
        .ok_or(SpendError::ResourceActions)?;
    if total_actions > policy.max_total_actions {
        return Err(SpendError::ResourceActions);
    }
    Ok(())
}

pub(crate) fn spend_preflight_error(error: crate::Error) -> SpendError {
    match error {
        crate::Error::UnsupportedConsensusBranch => SpendError::UnsupportedConsensusBranch,
        crate::Error::ConsensusBranchExpiry => SpendError::ConsensusBranchExpiry,
        crate::Error::PcztTooLarge => SpendError::ResourceBytes(error.to_string()),
        crate::Error::CollectionTooLarge => SpendError::ResourceCollections,
        _ => SpendError::Parse(error.to_string()),
    }
}

impl ValidatedSpendV2 {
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
    pub fn review(&self) -> &SpendReviewV2 {
        &self.review
    }
    pub fn required_signatures(&self) -> &[SignatureLocationV2] {
        &self.review.required_signatures
    }
    pub fn verified_facts(&self) -> &VerifiedSpendFactsV2 {
        &self.verified_facts
    }
    #[cfg(feature = "native-vault")]
    pub(crate) fn canonical_review_bytes(&self) -> Result<Vec<u8>, SpendError> {
        encode_review_cbor(&self.review)
    }
    #[cfg(all(test, feature = "native-vault"))]
    pub(crate) fn invalidate_review_hash_for_test(&mut self) {
        let mut bytes = *self.review_hash.as_bytes();
        bytes[0] ^= 1;
        self.review_hash = ReviewHash::new(bytes);
    }
    #[allow(dead_code)] // Used by the platform adapter once Root wires the native operation.
    pub(crate) fn account_commitment(&self) -> vault_protocol::AccountCommitment {
        self.account_commitment
    }

    #[cfg(any(test, feature = "test-authorization"))]
    pub fn authorize_for_test(self) -> AuthorizedSpendV2 {
        AuthorizedSpendV2 { validated: self }
    }

    #[allow(dead_code)] // Consumed only by the platform adapter's terminal finish path.
    pub(crate) fn authorize_native(self) -> AuthorizedSpendV2 {
        AuthorizedSpendV2 { validated: self }
    }
}

/// Verifies an exact child response against the validator-owned Compact PCZT
/// and retained facts. This grants no signing or original-PCZT application
/// authority and returns no partially verified signature set.
pub(crate) fn verify_spend_v2_response(
    validated: &ValidatedSpendV2,
    response: &SigningResponse,
) -> Result<(), SpendError> {
    if response.request_id != validated.request_id
        || response.account_commitment != validated.account_commitment
        || response.request_digest != validated.request_digest
        || response.review_hash != validated.review_hash
        || response.signatures.len() != validated.review.required_signatures.len()
    {
        return Err(SpendError::ReviewBinding);
    }
    for (signature, required) in response
        .signatures
        .iter()
        .zip(&validated.review.required_signatures)
    {
        if signature.pool
            != required
                .pool
                .signature_pool()
                .ok_or(SpendError::UnsupportedInputPool)?
            || signature.action_index != required.action_index
        {
            return Err(SpendError::ReviewBinding);
        }
    }

    let pczt = Pczt::parse(&validated.exact_pczt)
        .map_err(|error| SpendError::Parse(format!("{error:?}")))?;
    let pczt = if response
        .signatures
        .iter()
        .any(|signature| signature.pool == PoolId::Sapling)
    {
        Verifier::new(pczt)
            .with_sapling::<(), _>(|bundle| {
                for signature in response
                    .signatures
                    .iter()
                    .filter(|signature| signature.pool == PoolId::Sapling)
                {
                    let spend = bundle
                        .spends()
                        .get(signature.action_index as usize)
                        .ok_or(pczt::roles::verifier::SaplingError::Custom(()))?;
                    spend
                        .rk()
                        .verify(
                            &validated.review.shielded_sighash,
                            &signature.signature.into(),
                        )
                        .map_err(|_| pczt::roles::verifier::SaplingError::Custom(()))?;
                }
                Ok(())
            })
            .map_err(|_| SpendError::Signing("Sapling signature verification failed".to_owned()))?
            .finish()
    } else {
        pczt
    };
    let mut signer =
        Signer::new(pczt).map_err(|error| SpendError::Signing(format!("{error:?}")))?;
    for (signature, required) in response
        .signatures
        .iter()
        .zip(&validated.review.required_signatures)
    {
        match required.pool {
            ReviewPoolV2::Transparent => {
                let reviewed = validated
                    .review
                    .transparent_inputs
                    .iter()
                    .find(|input| input.action_index == required.action_index)
                    .ok_or(SpendError::MissingSignature {
                        pool: required.pool,
                        action_index: required.action_index,
                    })?;
                verify_transparent_input_signature(reviewed, &signature.signature)
                    .map_err(|error| SpendError::TransparentInput(error.to_string()))?;
            }
            ReviewPoolV2::Orchard | ReviewPoolV2::Ironwood => {
                let pool = match required.pool {
                    ReviewPoolV2::Orchard => orchard::ValuePool::Orchard,
                    ReviewPoolV2::Ironwood => orchard::ValuePool::Ironwood,
                    _ => unreachable!(),
                };
                signer
                    .apply_orchard_spend_auth_signature(&SpendAuthSignature::from_parts(
                        pool,
                        usize::try_from(required.action_index).map_err(|_| SpendError::Overflow)?,
                        signature.signature,
                    ))
                    .map_err(|error| SpendError::Signing(format!("{error:?}")))?;
            }
            ReviewPoolV2::Sapling => {} // Non-mutating original-PCZT check above.
        }
    }
    let _verified = signer.finish();
    Ok(())
}

pub struct AuthorizedSpendV2 {
    validated: ValidatedSpendV2,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct BindingV2 {
    request_digest: RequestDigest,
    effect_hash: [u8; 32],
    sighash: [u8; 32],
    review_hash: ReviewHash,
    required: Vec<SignatureLocationV2>,
    scope: SpendScopeV2,
}

impl From<&ValidatedSpendV2> for BindingV2 {
    fn from(value: &ValidatedSpendV2) -> Self {
        Self {
            request_digest: value.request_digest,
            effect_hash: value.review.effect_hash,
            sighash: value.review.shielded_sighash,
            review_hash: value.review_hash,
            required: value.review.required_signatures.clone(),
            scope: value.review.scope.clone(),
        }
    }
}

struct PoolAnalysis {
    pczt: Pczt,
    inputs: Vec<SpendInputV2>,
    outputs: Vec<SpendOutputV2>,
    required: Vec<SignatureLocationV2>,
    input_zat: u64,
    output_zat: u64,
    opaque_zero_output_count: u32,
    action_count: usize,
    required_input_dependencies: Vec<VerifiedShieldedInputFactV2>,
    verified_output_dependencies: Vec<VerifiedShieldedOutputFactV2>,
}

struct TransparentOutputAnalysis {
    review: Vec<SpendOutputV2>,
    facts: Vec<ReviewedTransparentOutput>,
}

trait SpendRequestView {
    fn request_id(&self) -> RequestId;
    fn network(&self) -> NetworkId;
    fn account_commitment(&self) -> vault_protocol::AccountCommitment;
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
    fn account_commitment(&self) -> vault_protocol::AccountCommitment {
        self.account_commitment
    }
    fn request_digest(&self) -> RequestDigest {
        self.request_digest
    }
    fn pczt(&self) -> &[u8] {
        self.pczt()
    }
    fn validate_digest(&self) -> Result<(), SpendError> {
        let expected = vault_protocol::compute_request_digest(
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

pub fn validate_spend_v2(
    policy: SpendPolicyV2,
    request: &SigningRequest,
    account: &AccountContext,
    scope: SpendScopeV2,
) -> Result<ValidatedSpendV2, SpendError> {
    validate_spend_request(policy, request, account, scope)
}

fn validate_spend_request<R: SpendRequestView>(
    policy: SpendPolicyV2,
    request: &R,
    account: &AccountContext,
    scope: SpendScopeV2,
) -> Result<ValidatedSpendV2, SpendError> {
    validate_spend_request_with_transparent(policy, request, account, scope, None)
}

/// The operation owner supplies the paired transparent context explicitly.
/// Ordinary callers cannot activate this authority. A unified native owner
/// must source both contexts from its selected process viewing identity and
/// apply its generation fence separately.
pub(crate) fn validate_spend_with_transparent_context(
    policy: SpendPolicyV2,
    request: &SigningRequest,
    account: &AccountContext,
    transparent: &TransparentAccountContext,
    scope: SpendScopeV2,
) -> Result<ValidatedSpendV2, SpendError> {
    validate_spend_request_with_transparent(policy, request, account, scope, Some(transparent))
}

fn validate_spend_request_with_transparent<R: SpendRequestView>(
    policy: SpendPolicyV2,
    request: &R,
    account: &AccountContext,
    scope: SpendScopeV2,
    transparent_context: Option<&TransparentAccountContext>,
) -> Result<ValidatedSpendV2, SpendError> {
    policy.validate()?;
    if request.network() != policy.network || account.network != policy.network {
        return Err(SpendError::NetworkMismatch);
    }
    if request.account_commitment() != account.account_commitment {
        return Err(SpendError::AccountMismatch);
    }
    request.validate_digest()?;
    bounded::preflight_spend(request.pczt(), policy.max_signer_pczt_bytes)
        .map_err(spend_preflight_error)?;

    let mut pczt = Pczt::parse(request.pczt()).map_err(|e| SpendError::Parse(format!("{e:?}")))?;
    validate_global(policy, &pczt)?;
    crate::validate_external_review_addresses(&pczt, &account.orchard_fvk).map_err(|error| {
        match error {
            crate::ReviewAddressInputError::ResourceLimit => SpendError::ResourceAddress,
            crate::ReviewAddressInputError::InvalidInput => {
                SpendError::InvalidAddress("invalid user address".to_owned())
            }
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
            )
            .map_err(|error| SpendError::TransparentInput(error.to_string()))?
        }
        None => Vec::new(),
    };

    let one_time_inputs = crate::one_time_spend::input_hints(&pczt)?;
    let orchard_memos = capture_memos(pczt.orchard());
    let ironwood_memos = capture_memos(pczt.ironwood());
    pczt.resolve_fields()
        .map_err(|e| SpendError::InvalidCommitment(format!("field resolution: {e}")))?;
    let signer =
        Signer::new(pczt.clone()).map_err(|e| SpendError::Parse(format!("signer: {e:?}")))?;
    let sighash = signer.shielded_sighash();
    let sapling = sapling_spend::analyze(policy, pczt, account.sapling_dfvk(), sighash)?;
    if sapling.input_zat != 0 {
        sapling_spend::require_payment_destinations(&sapling.pczt, account)?;
    }

    let orchard = analyze_pool(
        policy,
        sapling.pczt,
        ReviewPoolV2::Orchard,
        &account.orchard_fvk,
        &orchard_memos,
        &[],
        sighash,
    )?;
    let ironwood = analyze_pool(
        policy,
        orchard.pczt,
        ReviewPoolV2::Ironwood,
        &account.orchard_fvk,
        &ironwood_memos,
        &one_time_inputs,
        sighash,
    )?;
    if sapling.input_zat != 0
        && (orchard.opaque_zero_output_count != 0 || ironwood.opaque_zero_output_count != 0)
    {
        return Err(SpendError::InvalidCommitment(
            "incomplete Sapling padding review".to_owned(),
        ));
    }
    let pczt = ironwood.pczt;

    let transparent_output_analysis =
        analyze_transparent_outputs(policy.network, &pczt, transparent_context)?;
    let change_index_unusual = transparent_output_analysis
        .facts
        .iter()
        .any(transparent_change_index_unusual);
    if (orchard.input_zat != 0 || ironwood.input_zat != 0 || sapling.input_zat != 0)
        && transparent_output_analysis
            .review
            .iter()
            .any(|output| output.address_kind == AddressKindV2::Tex)
    {
        return Err(SpendError::UnsupportedShape("TEX transparent-only source"));
    }
    let transparent_actions = transparent_logical_actions(&pczt)?;
    let total_actions = orchard
        .action_count
        .checked_add(ironwood.action_count)
        .and_then(|value| value.checked_add(sapling.action_count))
        .and_then(|v| v.checked_add(transparent_actions))
        .ok_or(SpendError::ResourceActions)?;
    if total_actions > policy.max_total_actions {
        return Err(SpendError::ResourceActions);
    }
    let review_items = orchard
        .action_count
        .checked_mul(2)
        .and_then(|value| value.checked_add(ironwood.action_count.checked_mul(2)?))
        .and_then(|value| value.checked_add(transparent_inputs.len()))
        .and_then(|value| value.checked_add(pczt.transparent().outputs().len()))
        .and_then(|value| value.checked_add(sapling.inputs.len()))
        .and_then(|value| value.checked_add(sapling.outputs.len()))
        .ok_or(SpendError::ResourceReviewItems)?;
    if review_items > policy.max_review_items {
        return Err(SpendError::ResourceReviewItems);
    }

    let opaque_zero_outputs = [
        (ReviewPoolV2::Orchard, orchard.opaque_zero_output_count),
        (ReviewPoolV2::Ironwood, ironwood.opaque_zero_output_count),
    ]
    .into_iter()
    .filter_map(|(pool, count)| (count != 0).then_some(OpaqueZeroOutputCountV2 { pool, count }))
    .collect();

    let mut dependency_inputs = orchard.required_input_dependencies;
    dependency_inputs.extend(ironwood.required_input_dependencies);
    dependency_inputs.extend(sapling.required_input_dependencies);
    let mut dependency_outputs = orchard.verified_output_dependencies;
    dependency_outputs.extend(ironwood.verified_output_dependencies);
    dependency_outputs.extend(sapling.verified_output_dependencies);

    let mut inputs = orchard.inputs;
    inputs.extend(ironwood.inputs);
    inputs.extend(sapling.inputs);
    let mut unique_inputs = BTreeSet::new();
    if inputs
        .iter()
        .any(|input| !unique_inputs.insert((input.pool as u8, input.nullifier)))
    {
        return Err(SpendError::DuplicateInput);
    }
    let mut outputs = orchard.outputs;
    outputs.extend(ironwood.outputs);
    outputs.extend(sapling.outputs);
    outputs.extend(transparent_output_analysis.review);
    let mut required = orchard.required;
    required.extend(ironwood.required);
    required.extend(sapling.required);
    required.extend(transparent_inputs.iter().map(|input| SignatureLocationV2 {
        pool: ReviewPoolV2::Transparent,
        action_index: input.action_index,
    }));
    required.sort_by_key(|location| (location.pool as u8, location.action_index));
    if required.windows(2).any(|pair| pair[0] == pair[1]) {
        return Err(SpendError::DuplicateInput);
    }
    if required.len() > policy.max_required_signatures {
        return Err(SpendError::ResourceSignatures);
    }

    let transparent_output_zat = sum_outputs(&outputs, ReviewPoolV2::Transparent)?;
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
    let conventional_fee_zat = conventional_fee(total_actions)?;
    let fee_overpay_zat = fee_zat.saturating_sub(conventional_fee_zat);

    let external_payment_zat = outputs
        .iter()
        .filter(|output| {
            matches!(
                output.role,
                OutputRoleV2::ExternalPayment | OutputRoleV2::OwnedExternalPayment
            )
        })
        .try_fold(0u64, |sum, output| sum.checked_add(output.amount_zat))
        .ok_or(SpendError::Overflow)?;
    let nonowned_payment_zat = outputs
        .iter()
        .filter(|output| output.role == OutputRoleV2::ExternalPayment)
        .try_fold(0u64, |sum, output| sum.checked_add(output.amount_zat))
        .ok_or(SpendError::Overflow)?;
    let external_debit_zat = nonowned_payment_zat
        .checked_add(fee_zat)
        .ok_or(SpendError::Overflow)?;

    let effect_hash = transaction_effect_hash(pczt.clone())
        .map_err(|e| SpendError::InvalidCommitment(e.to_string()))?;
    validate_scope(policy, &scope, effect_hash, sighash, &inputs)?;
    let required_signature_count = required.len() as u32;

    let global = pczt.global();
    let mut review = SpendReviewV2 {
        schema_version: if transparent_context.is_some() {
            3
        } else {
            SPEND_REVIEW_SCHEMA_VERSION
        },
        request_id: *request.request_id().as_bytes(),
        request_digest: *request.request_digest().as_bytes(),
        network: policy.network.into(),
        account_commitment: *request.account_commitment().as_bytes(),
        transaction_version: *global.tx_version(),
        consensus_branch_id: *global.consensus_branch_id(),
        expiry_height: *global.expiry_height(),
        scope,
        effect_hash,
        shielded_sighash: sighash,
        inputs,
        transparent_inputs,
        outputs,
        opaque_zero_outputs,
        pool_balances: vec![
            pool_balance(ReviewPoolV2::Orchard, orchard.input_zat, orchard.output_zat),
            pool_balance(
                ReviewPoolV2::Ironwood,
                ironwood.input_zat,
                ironwood.output_zat,
            ),
            pool_balance(
                ReviewPoolV2::Transparent,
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
            ActionCountV2 {
                pool: ReviewPoolV2::Transparent,
                actions: transparent_actions as u32,
            },
            ActionCountV2 {
                pool: ReviewPoolV2::Orchard,
                actions: orchard.action_count as u32,
            },
            ActionCountV2 {
                pool: ReviewPoolV2::Ironwood,
                actions: ironwood.action_count as u32,
            },
        ],
        resource_usage: ResourceUsageV2 {
            signer_pczt_bytes: request
                .pczt()
                .len()
                .try_into()
                .map_err(|_| SpendError::ResourceBytes("length does not fit u32".to_owned()))?,
            total_actions: total_actions as u32,
            required_signatures: required_signature_count,
            review_cbor_bytes: 0,
        },
    };
    // Preserve every ordinary review byte when no Sapling bundle is present.
    if sapling.action_count != 0 {
        review.pool_balances.push(pool_balance(
            ReviewPoolV2::Sapling,
            sapling.input_zat,
            sapling.output_zat,
        ));
        review.action_counts.push(ActionCountV2 {
            pool: ReviewPoolV2::Sapling,
            actions: sapling.action_count as u32,
        });
    }
    stabilize_review_size(&mut review, policy.max_review_cbor_bytes)?;
    let review_hash = ReviewHash::new(hash_review(&review)?);

    let verified_facts = VerifiedSpendFactsV2 {
        effect_hash,
        shielded_sighash: sighash,
        shielded_inputs: dependency_inputs,
        shielded_outputs: dependency_outputs,
        transparent_inputs: review.transparent_inputs.clone(),
        transparent_outputs: transparent_output_analysis.facts,
    };

    Ok(ValidatedSpendV2 {
        exact_pczt: Zeroizing::new(request.pczt().to_vec()),
        policy,
        request_id: request.request_id(),
        account_commitment: request.account_commitment(),
        request_digest: request.request_digest(),
        review_hash,
        account: account.clone(),
        transparent_context: transparent_context.cloned(),
        review,
        verified_facts,
    })
}

pub fn sign_spend_v2(
    authorized: AuthorizedSpendV2,
    seed: &[u8],
) -> Result<SigningResponse, SpendError> {
    sign_operation_member(authorized.validated, seed)
}

pub(crate) fn sign_operation_member(
    validated: ValidatedSpendV2,
    seed: &[u8],
) -> Result<SigningResponse, SpendError> {
    // Scoped proof-key responses belong exclusively to the canonical round
    // owner. The retired flat response cannot carry this authority.
    if validated
        .required_signatures()
        .iter()
        .any(|location| location.pool == ReviewPoolV2::Sapling)
    {
        return Err(SpendError::WrongRequestProfile);
    }
    let signed = sign_validated_spend_v2(validated, seed)?;
    SigningResponse::new(
        signed.request_id,
        signed.account_commitment,
        signed.request_digest,
        signed.review_hash,
        signed.signatures,
    )
    .map_err(|e| SpendError::Protocol(e.to_string()))
}

pub(crate) struct SignedSpendV2 {
    pub(crate) request_id: RequestId,
    pub(crate) account_commitment: vault_protocol::AccountCommitment,
    pub(crate) request_digest: RequestDigest,
    pub(crate) review_hash: ReviewHash,
    #[cfg(all(test, feature = "native-vault"))]
    pub(crate) required: Vec<SignatureLocationV2>,
    pub(crate) signatures: Vec<ActionSignature>,
}

/// A bundle member whose complete immutable binding and seed-derived account
/// identity were revalidated. It is deliberately non-Clone and can only enter
/// the signing phase through the crate-private bundle path.
#[cfg(feature = "native-vault")]
pub(crate) struct RevalidatedBundleMember {
    validated: ValidatedSpendV2,
}

#[cfg(feature = "native-vault")]
impl RevalidatedBundleMember {
    pub(crate) fn collect_sapling_scopes(
        &self,
        scopes: &mut BTreeSet<SaplingKeyScope>,
    ) -> Result<(), SpendError> {
        scopes.extend(self.validated.sapling_scopes()?);
        Ok(())
    }
    pub(crate) fn validated(&self) -> &ValidatedSpendV2 {
        &self.validated
    }
}

fn sign_validated_spend_v2(
    validated: ValidatedSpendV2,
    seed: &[u8],
) -> Result<SignedSpendV2, SpendError> {
    revalidate_validated_spend(&validated)?;
    sign_revalidated_spend(validated, seed)
}

#[cfg(feature = "native-vault")]
pub(crate) fn revalidate_bundle_member_with_context(
    validated: ValidatedSpendV2,
    context: &crate::native_vault::FreshVaultSigningContext,
) -> Result<RevalidatedBundleMember, SpendError> {
    let fresh = revalidate_validated_spend(&validated)?;
    // Establish the complete selected O+T identity for every member before the
    // bundle signing phase can produce its first signature. This check is also
    // required for transparent-output-only members, whose ownership was
    // classified from the retained transparent context during review.
    if !context.verify_account(&validated.account) {
        return Err(SpendError::SeedMismatch);
    }
    if let Some(transparent_context) = &validated.transparent_context
        && !context.verify_transparent_context(transparent_context)
    {
        return Err(SpendError::SeedMismatch);
    }
    Ok(RevalidatedBundleMember { validated: fresh })
}

fn revalidate_validated_spend(
    validated: &ValidatedSpendV2,
) -> Result<ValidatedSpendV2, SpendError> {
    if ReviewHash::new(hash_review(&validated.review)?) != validated.review_hash {
        return Err(SpendError::ReviewBinding);
    }
    let expected = BindingV2::from(validated);
    let request = SigningRequest::new(
        validated.request_id,
        validated.policy.network,
        validated.account_commitment,
        validated.exact_pczt.to_vec(),
    )
    .map_err(|e| SpendError::Protocol(e.to_string()))?;
    let fresh = validate_spend_request_with_transparent(
        validated.policy,
        &request,
        &validated.account,
        validated.review.scope.clone(),
        validated.transparent_context.as_ref(),
    )?;
    if BindingV2::from(&fresh) != expected {
        return Err(SpendError::ReviewBinding);
    }

    Ok(fresh)
}

#[cfg(feature = "native-vault")]
pub(crate) fn sign_revalidated_bundle_member_with_keys(
    member: RevalidatedBundleMember,
    keys: &crate::native_vault::PreparedOperationSigningKeys,
) -> Result<SignedSpendV2, SpendError> {
    #[cfg(test)]
    observe_bundle_sign();
    sign_revalidated_spend_prepared(member.validated, keys)
}

#[cfg(feature = "native-vault")]
impl RevalidatedBundleMember {
    pub(crate) fn collect_transparent_children(&self, children: &mut BTreeSet<TransparentChildId>) {
        for input in &self.validated.review.transparent_inputs {
            children.insert(TransparentChildId {
                scope: input.scope,
                child_index: input.child_index,
                pubkey: input.pubkey,
            });
        }
    }
}

#[cfg(feature = "native-vault")]
fn sign_revalidated_spend_prepared(
    validated: ValidatedSpendV2,
    keys: &crate::native_vault::PreparedOperationSigningKeys,
) -> Result<SignedSpendV2, SpendError> {
    let sk = keys
        .orchard_spending_key()
        .map_err(|_| SpendError::SeedMismatch)?;
    let ask = SpendAuthorizingKey::from(&sk);
    let mut pczt =
        Pczt::parse(&validated.exact_pczt).map_err(|e| SpendError::Parse(format!("{e:?}")))?;
    pczt.resolve_fields()
        .map_err(|e| SpendError::InvalidCommitment(format!("field resolution: {e}")))?;
    let transparent_signatures = match &validated.transparent_context {
        Some(context) => sign_transparent_inputs_prepared(
            validated.policy.network,
            &pczt,
            context,
            &validated.account,
            &validated.review.transparent_inputs,
            keys,
        )
        .map_err(|error| SpendError::TransparentInput(error.to_string()))?,
        None => Vec::new(),
    };
    let (pczt, sapling_signatures) = sapling_spend::sign_prepared(pczt, &validated, keys)?;
    finish_revalidated_spend(
        validated,
        pczt,
        &ask,
        transparent_signatures,
        sapling_signatures,
    )
}

#[cfg(all(test, feature = "native-vault"))]
pub(crate) fn observe_bundle_sign() {
    BUNDLE_SIGN_OBSERVER.with(|count| count.set(count.get() + 1));
}

#[cfg(all(test, feature = "native-vault"))]
std::thread_local! {
    static BUNDLE_SIGN_OBSERVER: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

#[cfg(all(test, feature = "native-vault"))]
pub(crate) fn reset_bundle_sign_observer() {
    BUNDLE_SIGN_OBSERVER.with(|count| count.set(0));
}

#[cfg(all(test, feature = "native-vault"))]
pub(crate) fn bundle_sign_observer() -> usize {
    BUNDLE_SIGN_OBSERVER.with(std::cell::Cell::get)
}

fn sign_revalidated_spend(
    validated: ValidatedSpendV2,
    seed: &[u8],
) -> Result<SignedSpendV2, SpendError> {
    let sk = derive_matching_spending_key(&validated.account, seed)
        .map_err(|_| SpendError::SeedMismatch)?;
    let ask = SpendAuthorizingKey::from(&sk);
    let mut pczt =
        Pczt::parse(&validated.exact_pczt).map_err(|e| SpendError::Parse(format!("{e:?}")))?;
    pczt.resolve_fields()
        .map_err(|e| SpendError::InvalidCommitment(format!("field resolution: {e}")))?;
    let transparent_signatures = match &validated.transparent_context {
        Some(context) => sign_transparent_inputs(
            validated.policy.network,
            &pczt,
            context,
            &validated.account,
            &validated.review.transparent_inputs,
            seed,
        )
        .map_err(|error| SpendError::TransparentInput(error.to_string()))?,
        None => Vec::new(),
    };
    finish_revalidated_spend(validated, pczt, &ask, transparent_signatures, Vec::new())
}

fn finish_revalidated_spend(
    validated: ValidatedSpendV2,
    pczt: Pczt,
    ask: &SpendAuthorizingKey,
    transparent_signatures: Vec<crate::transparent_inputs::TransparentInputSignature>,
    sapling_signatures: Vec<ActionSignature>,
) -> Result<SignedSpendV2, SpendError> {
    let other_required: Vec<_> = validated
        .review
        .required_signatures
        .iter()
        .filter(|location| location.pool != ReviewPoolV2::Sapling)
        .cloned()
        .collect();
    let expected_sapling = validated.review.required_signatures.len() - other_required.len();
    if sapling_signatures.len() != expected_sapling {
        return Err(SpendError::WrongRequestProfile);
    }
    let signed = sign_shielded_actions(pczt, &other_required, ask)?;
    let mut signatures = Vec::with_capacity(validated.review.required_signatures.len());
    for location in &validated.review.required_signatures {
        let signature = if location.pool == ReviewPoolV2::Transparent {
            let signature = transparent_signatures
                .iter()
                .find(|signature| signature.action_index == location.action_index)
                .ok_or(SpendError::MissingSignature {
                    pool: location.pool,
                    action_index: location.action_index,
                })?;
            ActionSignature {
                pool: PoolId::Transparent,
                action_index: location.action_index,
                signature: signature.signature,
            }
        } else if location.pool == ReviewPoolV2::Sapling {
            sapling_signatures
                .iter()
                .find(|signature| signature.action_index == location.action_index)
                .ok_or(SpendError::MissingSignature {
                    pool: location.pool,
                    action_index: location.action_index,
                })?
                .clone()
        } else {
            shielded_action_signature(&signed, location)?
        };
        signatures.push(signature);
    }

    Ok(SignedSpendV2 {
        request_id: validated.request_id,
        account_commitment: validated.account_commitment,
        request_digest: validated.request_digest,
        review_hash: validated.review_hash,
        #[cfg(all(test, feature = "native-vault"))]
        required: validated.review.required_signatures,
        signatures,
    })
}

/// Shared signing primitive for already fully revalidated member purposes.
/// Admission and fresh selected-account verification remain with the owner.
pub(crate) fn sign_shielded_actions(
    pczt: Pczt,
    required: &[SignatureLocationV2],
    ask: &SpendAuthorizingKey,
) -> Result<Pczt, SpendError> {
    let mut signer = Signer::new(pczt).map_err(|e| SpendError::Signing(format!("{e:?}")))?;
    for location in required {
        match location.pool {
            ReviewPoolV2::Orchard => signer
                .sign_orchard(location.action_index as usize, ask)
                .map_err(|e| SpendError::Signing(format!("{e:?}")))?,
            ReviewPoolV2::Ironwood => signer
                .sign_ironwood(location.action_index as usize, ask)
                .map_err(|e| SpendError::Signing(format!("{e:?}")))?,
            ReviewPoolV2::Transparent => {} // Signed and bound independently above.
            ReviewPoolV2::Sapling => {
                return Err(SpendError::UnsupportedInputPool);
            }
        }
    }
    Ok(signer.finish())
}

pub(crate) fn shielded_action_signature(
    signed: &Pczt,
    location: &SignatureLocationV2,
) -> Result<ActionSignature, SpendError> {
    let bundle = match location.pool {
        ReviewPoolV2::Orchard => signed.orchard(),
        ReviewPoolV2::Ironwood => signed.ironwood(),
        _ => return Err(SpendError::UnsupportedInputPool),
    };
    let signature = bundle
        .actions()
        .get(location.action_index as usize)
        .and_then(|action| *action.spend().spend_auth_sig())
        .ok_or(SpendError::MissingSignature {
            pool: location.pool,
            action_index: location.action_index,
        })?;
    Ok(ActionSignature {
        pool: location
            .pool
            .signature_pool()
            .ok_or(SpendError::UnsupportedInputPool)?,
        action_index: location.action_index,
        signature,
    })
}

/// Test-only bridge used by the whole-operation prototype. It deliberately
/// returns no protocol response and grants no production signing authority.
#[cfg(all(test, feature = "native-vault"))]
pub(crate) struct OperationNodeSignaturesForTest {
    pub(crate) request_digest: [u8; 32],
    pub(crate) review_hash: [u8; 32],
    pub(crate) effect_hash: [u8; 32],
    pub(crate) shielded_sighash: [u8; 32],
    pub(crate) required: Vec<SignatureLocationV2>,
    pub(crate) signatures: Vec<ActionSignature>,
}

#[cfg(all(test, feature = "native-vault"))]
pub(crate) fn sign_validated_operation_node_for_test(
    validated: ValidatedSpendV2,
    seed: &[u8],
) -> Result<OperationNodeSignaturesForTest, SpendError> {
    let effect_hash = *validated.effect_hash();
    let shielded_sighash = *validated.shielded_sighash();
    let signed = sign_validated_spend_v2(validated, seed)?;
    Ok(OperationNodeSignaturesForTest {
        request_digest: *signed.request_digest.as_bytes(),
        review_hash: *signed.review_hash.as_bytes(),
        effect_hash,
        shielded_sighash,
        required: signed.required,
        signatures: signed.signatures,
    })
}

fn validate_global(policy: SpendPolicyV2, pczt: &Pczt) -> Result<(), SpendError> {
    let global = pczt.global();
    let version_ok = match *global.tx_version() {
        V5_TX_VERSION => *global.version_group_id() == V5_VERSION_GROUP_ID,
        V6_TX_VERSION => *global.version_group_id() == V6_VERSION_GROUP_ID,
        _ => false,
    };
    if !version_ok {
        return Err(SpendError::UnsupportedTransactionVersion);
    }
    if *global.consensus_branch_id() != u32::from(policy.consensus_branch) {
        return Err(SpendError::UnsupportedConsensusBranch);
    }
    let wire = decode_global(global).map_err(|e| SpendError::Parse(e.to_string()))?;
    if wire.coin_type != coin_type(policy.network) {
        return Err(SpendError::NetworkMismatch);
    }
    policy
        .consensus_branch
        .validate_expiry(policy.network, *global.expiry_height())
        .map_err(|_| SpendError::ConsensusBranchExpiry)?;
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
    policy: SpendPolicyV2,
    pczt: &Pczt,
    scope: &SpendScopeV2,
) -> Result<(), SpendError> {
    let orchard = pczt.orchard().actions().len();
    let ironwood = pczt.ironwood().actions().len();
    let sapling_spends = pczt.sapling().spends().len();
    let sapling_outputs = pczt.sapling().outputs().len();
    if orchard > policy.max_actions_per_pool
        || ironwood > policy.max_actions_per_pool
        || sapling_spends > policy.max_actions_per_pool
        || sapling_outputs > policy.max_actions_per_pool
    {
        return Err(SpendError::ResourceActions);
    }
    let transparent_outputs = pczt.transparent().outputs().len();
    let transparent_inputs = pczt.transparent().inputs().len();
    if transparent_inputs > policy.max_required_signatures {
        return Err(SpendError::ResourceSignatures);
    }
    let orchard_items = orchard
        .checked_mul(2)
        .ok_or(SpendError::ResourceReviewItems)?;
    let ironwood_items = ironwood
        .checked_mul(2)
        .ok_or(SpendError::ResourceReviewItems)?;
    let mut review_items = orchard_items
        .checked_add(ironwood_items)
        .and_then(|value| value.checked_add(sapling_spends))
        .and_then(|value| value.checked_add(sapling_outputs))
        .and_then(|value| value.checked_add(transparent_inputs))
        .and_then(|value| value.checked_add(transparent_outputs))
        .ok_or(SpendError::ResourceReviewItems)?;
    if let SpendScopeV2::Dependent(approved) = scope {
        if !policy.allow_dependent {
            return Err(SpendError::DependentNotEnabled);
        }
        if *pczt.global().tx_version() != V6_TX_VERSION {
            return Err(SpendError::DependentRequiresV6);
        }
        let plan = approved.plan();
        review_items = review_items
            .checked_add(plan.parent_effect_hashes.len())
            .and_then(|value| value.checked_add(plan.allowed_anchor_updates.len()))
            .ok_or(SpendError::ResourceReviewItems)?;
        if plan.parent_effect_hashes.len() > policy.max_review_items
            || plan.allowed_anchor_updates.len() > policy.max_required_signatures
        {
            return Err(SpendError::ResourceReviewItems);
        }
    }
    if review_items > policy.max_review_items {
        return Err(SpendError::ResourceReviewItems);
    }
    Ok(())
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

fn conventional_fee(logical_actions: usize) -> Result<u64, SpendError> {
    ZIP317_REV0_MARGINAL_FEE_ZAT
        .checked_mul(logical_actions.max(ZIP317_REV0_GRACE_ACTIONS as usize) as u64)
        .ok_or(SpendError::Overflow)
}

fn stabilize_review_size(
    review: &mut SpendReviewV2,
    max_review_cbor_bytes: usize,
) -> Result<(), SpendError> {
    for _ in 0..4 {
        let encoded = encode_review_cbor(review)?;
        if encoded.len() > max_review_cbor_bytes {
            return Err(SpendError::ResourceReviewBytes);
        }
        let length = u32::try_from(encoded.len()).map_err(|_| SpendError::ResourceReviewBytes)?;
        if review.resource_usage.review_cbor_bytes == length {
            return Ok(());
        }
        review.resource_usage.review_cbor_bytes = length;
    }
    Err(SpendError::ReviewEncoding(
        "review length did not stabilize".to_owned(),
    ))
}

fn capture_memos(bundle: &pczt::orchard::Bundle) -> Vec<Option<[u8; 512]>> {
    bundle
        .actions()
        .iter()
        .map(|action| match action.output().enc_ciphertext() {
            EncCiphertext::MemoPlaintext(memo) => Some(memo.to_memo()),
            EncCiphertext::Encrypted(_) => None,
        })
        .collect()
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

fn analyze_pool(
    policy: SpendPolicyV2,
    pczt: Pczt,
    pool: ReviewPoolV2,
    fvk: &orchard::keys::FullViewingKey,
    memos: &[Option<[u8; 512]>],
    one_time_inputs: &[Option<crate::one_time_spend::InputHint>],
    sighash: [u8; 32],
) -> Result<PoolAnalysis, SpendError> {
    let raw_bundle = match pool {
        ReviewPoolV2::Orchard => pczt.orchard(),
        ReviewPoolV2::Ironwood => pczt.ironwood(),
        _ => return Err(SpendError::UnsupportedInputPool),
    };
    if pool == ReviewPoolV2::Ironwood && one_time_inputs.len() != raw_bundle.actions().len() {
        return Err(SpendError::UnsupportedShape("one-time input count"));
    }
    let has_one_time = one_time_inputs.iter().any(Option::is_some);
    let mut has_base_internal_marker = false;
    let mut has_delegation_action = false;
    let mut inputs = Vec::new();
    let mut outputs = Vec::new();
    let mut required = Vec::new();
    let mut input_zat = 0u64;
    let mut output_zat = 0u64;
    let mut opaque_zero_output_count = 0u32;
    let mut action_count = 0usize;
    let mut declared = None;
    let mut required_input_dependencies = Vec::new();
    let mut verified_output_dependencies = Vec::new();

    let verify =
        |bundle: &orchard::pczt::Bundle| -> Result<_, pczt::roles::verifier::OrchardError<String>> {
            action_count = bundle.actions().len();
            if action_count > policy.max_actions_per_pool {
                return Err(custom("per-pool action limit exceeded"));
            }
            let expected_flags = match pool {
                ReviewPoolV2::Orchard => 0b0000_0011,
                ReviewPoolV2::Ironwood => 0b0000_0111,
                _ => unreachable!(),
            };
            if bundle.flag_byte() != expected_flags {
                return Err(custom("non-canonical pool flags"));
            }
            bundle.verify_cross_address_restriction()?;
            for (index, action) in bundle.actions().iter().enumerate() {
                if action.spend().dummy_sk().is_some() {
                    return Err(custom(format!("action {index}: dummy key disclosed")));
                }
                action
                    .verify_cv_net()
                    .map_err(pczt_verify("cv_net", index))?;
                action
                    .output()
                    .verify_note_commitment(action.spend())
                    .map_err(pczt_verify("note commitment", index))?;
                let output_commitment = action.output().cmx().to_bytes();
                let spend_value = action
                    .spend()
                    .value()
                    .ok_or_else(|| custom(format!("action {index}: missing spend value")))?
                    .inner();
                let output_value = action
                    .output()
                    .value()
                    .ok_or_else(|| custom(format!("action {index}: missing output value")))?
                    .inner();
                ensure_money(spend_value).map_err(|_| custom("input exceeds MAX_MONEY"))?;
                ensure_money(output_value).map_err(|_| custom("output exceeds MAX_MONEY"))?;
                input_zat = input_zat
                    .checked_add(spend_value)
                    .ok_or_else(|| custom("input overflow"))?;
                output_zat = output_zat
                    .checked_add(output_value)
                    .ok_or_else(|| custom("output overflow"))?;

                let is_preauthorized_dummy = spend_value == 0
                    && action.spend().spend_auth_sig().is_some()
                    && action.spend().verify_nullifier(None).is_ok()
                    && action.spend().verify_rk(None).is_ok();
                let hint = one_time_inputs.get(index).copied().flatten();
                if is_preauthorized_dummy && hint.is_some() {
                    return Err(custom("one-time metadata on dummy input"));
                }
                let derived = hint
                    .map(|hint| hint.derive(fvk))
                    .transpose()
                    .map_err(|_| custom("one-time input derivation"))?;
                let input_fvk = derived.as_ref().unwrap_or(fvk);
                if !is_preauthorized_dummy {
                    if (hint.is_some() && action.spend().fvk().is_none())
                        || action
                            .spend()
                            .fvk()
                            .as_ref()
                            .is_some_and(|embedded| embedded != input_fvk)
                    {
                        return Err(custom("input full viewing key mismatch"));
                    }
                    let recipient = action
                        .spend()
                        .recipient()
                        .ok_or_else(|| custom("missing input recipient"))?;
                    if hint.is_some() {
                        if recipient != input_fvk.address_at(0u64, orchard::keys::Scope::External) {
                            return Err(custom("one-time input recipient mismatch"));
                        }
                    } else if fvk.scope_for_address(&recipient).is_none() {
                        return Err(custom("standard input recipient mismatch"));
                    }
                }
                if is_preauthorized_dummy {
                    let signature = action
                        .spend()
                        .spend_auth_sig()
                        .as_ref()
                        .expect("dummy classification checked the signature");
                    action
                        .spend()
                        .rk()
                        .verify(&sighash, signature)
                        .map_err(|_| custom(format!("action {index}: invalid dummy signature")))?;
                    inputs.push(SpendInputV2 {
                        pool,
                        action_index: index as u32,
                        value_zat: 0,
                        nullifier: action.spend().nullifier().to_bytes(),
                        randomized_key: action.spend().rk().into(),
                        authorization: InputAuthorizationV2::PreauthorizedDummy,
                        address_source: AddressSourceV2::Standard,
                    });
                } else if action.spend().verify_nullifier(Some(input_fvk)).is_ok()
                    && action.spend().verify_rk(Some(input_fvk)).is_ok()
                {
                    if action.spend().spend_auth_sig().is_some() {
                        return Err(custom(format!(
                            "action {index}: owned spend already signed"
                        )));
                    }
                    required.push(SignatureLocationV2 {
                        pool,
                        action_index: index as u32,
                    });
                    let recipient = action.spend().recipient().ok_or_else(|| {
                        custom(format!("action {index}: missing spend recipient"))
                    })?;
                    let rho = action
                        .spend()
                        .rho()
                        .ok_or_else(|| custom(format!("action {index}: missing spend rho")))?;
                    let rseed = action
                        .spend()
                        .rseed()
                        .ok_or_else(|| custom(format!("action {index}: missing spend rseed")))?;
                    let note = Note::from_parts(
                        recipient,
                        NoteValue::from_raw(spend_value),
                        rho,
                        rseed,
                        *action.spend().note_version(),
                    )
                    .into_option()
                    .ok_or_else(|| custom(format!("action {index}: invalid spend note")))?;
                    required_input_dependencies.push(VerifiedShieldedInputFactV2 {
                        pool,
                        action_index: index as u32,
                        value_zat: spend_value,
                        recipient: recipient.to_raw_address_bytes(),
                        nullifier: action.spend().nullifier().to_bytes(),
                        note_commitment: ExtractedNoteCommitment::from(note.commitment())
                            .to_bytes(),
                    });
                    inputs.push(SpendInputV2 {
                        pool,
                        action_index: index as u32,
                        value_zat: spend_value,
                        nullifier: action.spend().nullifier().to_bytes(),
                        randomized_key: action.spend().rk().into(),
                        authorization: InputAuthorizationV2::Required,
                        address_source: hint
                            .map_or(AddressSourceV2::Standard, |hint| hint.source()),
                    });
                } else {
                    return Err(custom(format!("action {index}: foreign spend")));
                }

                // Governance metadata is outside the transaction sighash.
                // Reserve each verified Ironwood delegation action even when
                // extra payment/padding actions or a different expiry surround
                // it. Owned zero outputs and preauthorized dummy inputs remain
                // ordinary payment facts, not a delegation predicate.
                if pool == ReviewPoolV2::Ironwood
                    && spend_value == 1
                    && output_value == 0
                    && action
                        .output()
                        .recipient()
                        .is_some_and(|recipient| fvk.scope_for_address(&recipient).is_none())
                {
                    has_delegation_action = true;
                }

                if pool == ReviewPoolV2::Ironwood
                    && action.output().recipient().is_some_and(|recipient| {
                        fvk.scope_for_address(&recipient) == Some(orchard::keys::Scope::Internal)
                    })
                {
                    has_base_internal_marker = true;
                }
                if output_value == 0 {
                    let complete_review = (|| {
                        let recipient = action.output().recipient().as_ref()?;
                        let owned_scope = fvk.scope_for_address(recipient);
                        let (role, address) = match owned_scope {
                            Some(Scope::External) => (
                                OutputRoleV2::OwnedExternalPayment,
                                orchard_only_address(policy.network, recipient),
                            ),
                            Some(Scope::Internal) => (
                                OutputRoleV2::OwnedInternal,
                                orchard_only_address(policy.network, recipient),
                            ),
                            None => {
                                let address = action.output().user_address().as_ref()?;
                                crate::verify_user_address(policy.network, address, recipient)
                                    .ok()?;
                                (OutputRoleV2::ExternalPayment, address.clone())
                            }
                        };
                        let memo = memos.get(index).and_then(|memo| *memo)?;
                        let memo_kind = match classify_memo(memo).ok()? {
                            MemoKind::Empty => SpendMemoKindV2::Empty,
                            MemoKind::Text => SpendMemoKindV2::Text,
                            MemoKind::Arbitrary => SpendMemoKindV2::Arbitrary,
                        };
                        let address_kind = classify_address_kind(policy.network, &address).ok()?;
                        Some((role, address, memo, memo_kind, address_kind))
                    })();
                    let Some((role, address, memo, memo_kind, address_kind)) = complete_review
                    else {
                        // Known non-empty plaintext must never disappear into
                        // the padding count when display metadata is missing.
                        if memos.get(index).and_then(|memo| *memo).is_some_and(|memo| {
                            memo.iter().any(|byte| *byte != 0)
                                && !matches!(classify_memo(memo), Ok(MemoKind::Empty))
                        }) {
                            return Err(custom(format!(
                                "action {index}: incomplete zero-output review"
                            )));
                        }
                        opaque_zero_output_count = opaque_zero_output_count
                            .checked_add(1)
                            .ok_or_else(|| custom("opaque zero-output count overflow"))?;
                        verified_output_dependencies.push(VerifiedShieldedOutputFactV2 {
                            pool,
                            action_index: index as u32,
                            value_zat: 0,
                            receiver: None,
                            role: None,
                            note_commitment: output_commitment,
                        });
                        continue;
                    };
                    let recipient = action
                        .output()
                        .recipient()
                        .as_ref()
                        .expect("complete zero-output review checked the recipient");
                    let receiver = recipient.to_raw_address_bytes();
                    verified_output_dependencies.push(VerifiedShieldedOutputFactV2 {
                        pool,
                        action_index: index as u32,
                        value_zat: 0,
                        // Preserve the graph fact: zero-value outputs are not
                        // promoted into dependency edges by display metadata.
                        receiver: None,
                        role: None,
                        note_commitment: output_commitment,
                    });
                    outputs.push(SpendOutputV2 {
                        pool,
                        action_index: index as u32,
                        role,
                        address_kind,
                        receiver_kind: ReceiverKindV2::Orchard,
                        address,
                        receiver: receiver.to_vec(),
                        amount_zat: 0,
                        memo: Some(memo.to_vec()),
                        memo_kind,
                    });
                    continue;
                }
                let recipient = action
                    .output()
                    .recipient()
                    .as_ref()
                    .ok_or_else(|| custom(format!("action {index}: missing recipient")))?;
                let owned_scope = fvk.scope_for_address(recipient);
                let (role, address) = match owned_scope {
                    Some(Scope::External) => (
                        OutputRoleV2::OwnedExternalPayment,
                        orchard_only_address(policy.network, recipient),
                    ),
                    Some(Scope::Internal) => (
                        OutputRoleV2::OwnedInternal,
                        orchard_only_address(policy.network, recipient),
                    ),
                    None => {
                        let address = action.output().user_address().as_ref().ok_or_else(|| {
                            custom(format!("action {index}: missing user address"))
                        })?;
                        crate::verify_user_address(policy.network, address, recipient)
                            .map_err(|e| custom(format!("action {index}: {e}")))?;
                        (OutputRoleV2::ExternalPayment, address.clone())
                    }
                };
                let memo = memos
                    .get(index)
                    .and_then(|memo| *memo)
                    .ok_or_else(|| custom(format!("action {index}: missing memo plaintext")))?;
                let memo_kind = match classify_memo(memo)
                    .map_err(|e| custom(format!("action {index}: {e}")))?
                {
                    MemoKind::Empty => SpendMemoKindV2::Empty,
                    MemoKind::Text => SpendMemoKindV2::Text,
                    MemoKind::Arbitrary => SpendMemoKindV2::Arbitrary,
                };
                let receiver = recipient.to_raw_address_bytes();
                verified_output_dependencies.push(VerifiedShieldedOutputFactV2 {
                    pool,
                    action_index: index as u32,
                    value_zat: output_value,
                    receiver: Some(receiver),
                    role: Some(role),
                    note_commitment: output_commitment,
                });
                outputs.push(SpendOutputV2 {
                    pool,
                    action_index: index as u32,
                    role,
                    address_kind: classify_address_kind(policy.network, &address)
                        .map_err(|e| custom(format!("action {index}: {e}")))?,
                    // Ironwood currently uses the Orchard receiver encoding; the selected
                    // action pool remains independently visible in `pool`.
                    receiver_kind: ReceiverKindV2::Orchard,
                    address,
                    receiver: receiver.to_vec(),
                    amount_zat: output_value,
                    memo: Some(memo.to_vec()),
                    memo_kind,
                });
            }
            if has_one_time && !has_base_internal_marker {
                return Err(custom("one-time spend lacks base internal Ironwood marker"));
            }
            let (magnitude, sign) = bundle.value_sum().magnitude_sign();
            declared = Some((magnitude, matches!(sign, Sign::Negative)));
            Ok(())
        };

    let verifier = Verifier::new(pczt);
    let pczt = match pool {
        ReviewPoolV2::Orchard => verifier.with_orchard::<String, _>(verify),
        ReviewPoolV2::Ironwood => verifier.with_ironwood::<String, _>(verify),
        _ => unreachable!(),
    }
    .map_err(|e| SpendError::InvalidCommitment(format!("{e:?}")))?
    .finish();

    if has_delegation_action {
        return Err(SpendError::UnsupportedShape("delegation-shaped payment"));
    }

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
    if pool == ReviewPoolV2::Orchard {
        require_no_orchard_inflow(input_zat, output_zat)?;
    }
    Ok(PoolAnalysis {
        pczt,
        inputs,
        outputs,
        required,
        input_zat,
        output_zat,
        opaque_zero_output_count,
        action_count,
        required_input_dependencies,
        verified_output_dependencies,
    })
}

fn analyze_transparent_outputs(
    network: NetworkId,
    pczt: &Pczt,
    context: Option<&TransparentAccountContext>,
) -> Result<TransparentOutputAnalysis, SpendError> {
    let mut result = Vec::new();
    let mut facts = Vec::new();
    let classifications = context
        .map(|context| {
            classify_transparent_outputs(network, pczt, context, PROVISIONAL_MAX_REVIEW_ITEMS)
        })
        .transpose()
        .map_err(|error| SpendError::TransparentInput(error.to_string()))?;
    Verifier::new(pczt.clone())
        .with_transparent::<String, _>(|bundle| {
            if context.is_none() && !bundle.inputs().is_empty() {
                return Err(pczt::roles::verifier::TransparentError::Custom(
                    "transparent inputs are unsupported".to_owned(),
                ));
            }
            for (index, output) in bundle.outputs().iter().enumerate() {
                let classification = classifications
                    .as_ref()
                    .map(|items| &items[index].classification);
                let role = match classification {
                    Some(TransparentOutputClassification::VerifiedChange { .. }) => {
                        OutputRoleV2::OwnedInternal
                    }
                    Some(TransparentOutputClassification::OwnedExternal { .. }) => {
                        OutputRoleV2::OwnedExternalPayment
                    }
                    _ => OutputRoleV2::ExternalPayment,
                };
                let derived_address = match classification {
                    Some(TransparentOutputClassification::VerifiedChange { pubkey, .. })
                    | Some(TransparentOutputClassification::OwnedExternal { pubkey, .. }) => {
                        let pubkey = secp256k1::PublicKey::from_slice(pubkey)
                            .expect("ownership validator checked compressed public key");
                        Some(
                            ZcashAddress::Transparent(
                                transparent::address::TransparentAddress::from_pubkey(&pubkey),
                            )
                            .encode(&network_params(network)),
                        )
                    }
                    _ if context.is_some() => {
                        transparent::address::TransparentAddress::from_script_pubkey(
                            output.script_pubkey(),
                        )
                        .map(|address| {
                            ZcashAddress::Transparent(address).encode(&network_params(network))
                        })
                    }
                    _ => None,
                };
                let address = output
                    .user_address()
                    .as_ref()
                    .or(derived_address.as_ref())
                    .ok_or_else(|| {
                        pczt::roles::verifier::TransparentError::Custom(format!(
                            "output {index}: missing user address"
                        ))
                    })?;
                let decoded =
                    ZcashAddress::decode(&network_params(network), address).ok_or_else(|| {
                        pczt::roles::verifier::TransparentError::Custom(format!(
                            "output {index}: invalid address"
                        ))
                    })?;
                if decoded.encode(&network_params(network)) != *address {
                    return Err(pczt::roles::verifier::TransparentError::Custom(format!(
                        "output {index}: non-canonical address"
                    )));
                }
                let (taddr, address_kind) = match decoded {
                    ZcashAddress::Transparent(address) => (address, AddressKindV2::Transparent),
                    ZcashAddress::Tex(hash) if context.is_some() => (
                        transparent::address::TransparentAddress::PublicKeyHash(hash),
                        AddressKindV2::Tex,
                    ),
                    _ => {
                        return Err(pczt::roles::verifier::TransparentError::Custom(format!(
                            "output {index}: address is not transparent"
                        )));
                    }
                };
                if taddr.script() != *output.script_pubkey() {
                    return Err(pczt::roles::verifier::TransparentError::Custom(format!(
                        "output {index}: address/script mismatch"
                    )));
                }
                let value_zat = u64::from(*output.value());
                ensure_money(value_zat).map_err(|_| {
                    pczt::roles::verifier::TransparentError::Custom(format!(
                        "output {index}: value exceeds MAX_MONEY"
                    ))
                })?;
                facts.push(
                    classifications
                        .as_ref()
                        .map(|items| items[index].clone())
                        .unwrap_or_else(|| ReviewedTransparentOutput {
                            action_index: index as u32,
                            value_zat,
                            script_pubkey: output.script_pubkey().to_bytes(),
                            classification: TransparentOutputClassification::External,
                        }),
                );
                result.push(SpendOutputV2 {
                    pool: ReviewPoolV2::Transparent,
                    action_index: index as u32,
                    role,
                    address_kind,
                    receiver_kind: ReceiverKindV2::Transparent,
                    address: address.clone(),
                    receiver: output.script_pubkey().to_bytes(),
                    amount_zat: value_zat,
                    memo: None,
                    memo_kind: SpendMemoKindV2::None,
                });
            }
            Ok(())
        })
        .map_err(|e| SpendError::InvalidAddress(format!("{e:?}")))?;
    Ok(TransparentOutputAnalysis {
        review: result,
        facts,
    })
}

fn classify_address_kind(network: NetworkId, address: &str) -> Result<AddressKindV2, &'static str> {
    match ZcashAddress::decode(&network_params(network), address).ok_or("invalid address")? {
        ZcashAddress::Unified(_) => Ok(AddressKindV2::Unified),
        ZcashAddress::Sapling(_) => Ok(AddressKindV2::Sapling),
        ZcashAddress::Transparent(_) => Ok(AddressKindV2::Transparent),
        ZcashAddress::Tex(_) => Ok(AddressKindV2::Tex),
    }
}

fn pool_balance(pool: ReviewPoolV2, input_zat: u64, output_zat: u64) -> PoolBalanceV2 {
    PoolBalanceV2 {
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

fn sum_outputs(outputs: &[SpendOutputV2], pool: ReviewPoolV2) -> Result<u64, SpendError> {
    outputs
        .iter()
        .filter(|output| output.pool == pool)
        .try_fold(0u64, |sum, output| sum.checked_add(output.amount_zat))
        .ok_or(SpendError::Overflow)
}

fn validate_scope(
    policy: SpendPolicyV2,
    scope: &SpendScopeV2,
    effect_hash: [u8; 32],
    sighash: [u8; 32],
    inputs: &[SpendInputV2],
) -> Result<(), SpendError> {
    match scope {
        SpendScopeV2::Single => Ok(()),
        SpendScopeV2::Dependent(approved) => {
            if !policy.allow_dependent {
                return Err(SpendError::DependentNotEnabled);
            }
            let dependent = approved.plan();
            if dependent.operation_id == [0; 32]
                || dependent.parent_effect_hashes.is_empty()
                || dependent.allowed_anchor_updates.is_empty()
            {
                return Err(SpendError::MissingDependentAuthority);
            }
            if dependent.approved_effect_hash != effect_hash
                || dependent.approved_sighash != sighash
            {
                return Err(SpendError::DeferredMutation);
            }
            let mut actual = inputs
                .iter()
                .filter(|input| input.authorization == InputAuthorizationV2::Required)
                .map(|input| (input.pool as u8, input.action_index, input.nullifier))
                .collect::<Vec<_>>();
            let mut allowed = dependent
                .allowed_anchor_updates
                .iter()
                .map(|update| (update.pool as u8, update.action_index, update.nullifier))
                .collect::<Vec<_>>();
            actual.sort_unstable();
            allowed.sort_unstable();
            allowed.dedup();
            if actual != allowed {
                return Err(SpendError::DependentAuthorityMismatch);
            }
            Ok(())
        }
    }
}

/// Hashes historical public-fixture review identity fields without admitting
/// that historical account profile or granting signing authority.
///
/// The fixture caller must independently establish that the current account
/// and frozen account have the same transaction viewing keys. Economic facts
/// are retained from complete current-account validation; only the old account
/// commitment and its request digest are projected for the old response check.
#[cfg(any(test, feature = "test-authorization"))]
pub fn review_hash_for_account_projection_for_test(
    review: &SpendReviewV2,
    account_commitment: vault_protocol::AccountCommitment,
    request_digest: vault_protocol::RequestDigest,
) -> Result<vault_protocol::ReviewHash, SpendError> {
    let mut historical = review.clone();
    historical.account_commitment = *account_commitment.as_bytes();
    historical.request_digest = *request_digest.as_bytes();
    hash_review(&historical).map(vault_protocol::ReviewHash::new)
}

fn hash_review(review: &SpendReviewV2) -> Result<[u8; 32], SpendError> {
    let encoded = encode_review_cbor(review)?;
    let mut hasher = Sha256::new();
    hasher.update(if review.schema_version == 3 {
        b"zcash-offline-signer/spend-review/v3".as_slice()
    } else {
        b"zcash-offline-signer/spend-review/v2".as_slice()
    });
    hasher.update([0]);
    hasher.update(encoded);
    Ok(hasher.finalize().into())
}

type CborError = minicbor::encode::Error<std::convert::Infallible>;

/// Canonical schema-2 review encoding. Fixed arrays avoid map ordering and field-name
/// ambiguities; enum discriminants are frozen by the schema handoff.
fn encode_review_cbor(review: &SpendReviewV2) -> Result<Vec<u8>, SpendError> {
    fn pool(value: ReviewPoolV2) -> u8 {
        match value {
            ReviewPoolV2::Transparent => 0,
            ReviewPoolV2::Sapling => 1,
            ReviewPoolV2::Orchard => 2,
            ReviewPoolV2::Ironwood => 3,
        }
    }
    fn network(value: ReviewNetwork) -> u8 {
        match value {
            ReviewNetwork::Testnet => 0,
            ReviewNetwork::Mainnet => 1,
        }
    }
    fn input_auth(value: InputAuthorizationV2) -> u8 {
        match value {
            InputAuthorizationV2::Required => 0,
            InputAuthorizationV2::PreauthorizedDummy => 1,
        }
    }
    fn output_role(value: OutputRoleV2) -> u8 {
        match value {
            OutputRoleV2::ExternalPayment => 0,
            OutputRoleV2::OwnedExternalPayment => 1,
            OutputRoleV2::OwnedInternal => 2,
        }
    }
    fn address_kind(value: AddressKindV2) -> u8 {
        match value {
            AddressKindV2::Unified => 0,
            AddressKindV2::Sapling => 1,
            AddressKindV2::Transparent => 2,
            AddressKindV2::Tex => 3,
        }
    }
    fn receiver_kind(value: ReceiverKindV2) -> u8 {
        match value {
            ReceiverKindV2::Transparent => 0,
            ReceiverKindV2::Sapling => 1,
            ReceiverKindV2::Orchard => 2,
        }
    }
    fn memo_kind(value: SpendMemoKindV2) -> u8 {
        match value {
            SpendMemoKindV2::None => 0,
            SpendMemoKindV2::Empty => 1,
            SpendMemoKindV2::Text => 2,
            SpendMemoKindV2::Arbitrary => 3,
        }
    }
    fn encode_scope(
        e: &mut minicbor::Encoder<Vec<u8>>,
        scope: &SpendScopeV2,
    ) -> Result<(), CborError> {
        match scope {
            SpendScopeV2::Single => {
                e.array(1)?.u8(0)?;
            }
            SpendScopeV2::Dependent(approved) => {
                let value = approved.plan();
                e.array(11)?.u8(1)?.bytes(&value.operation_id)?;
                e.array(value.parent_effect_hashes.len() as u64)?;
                for parent in &value.parent_effect_hashes {
                    e.bytes(parent)?;
                }
                e.u32(value.stage_index)?
                    .u32(value.part_index)?
                    .u32(value.scheduled_height)?
                    .u32(value.target_height)?
                    .bytes(&value.approved_effect_hash)?
                    .bytes(&value.approved_sighash)?;
                e.array(value.allowed_anchor_updates.len() as u64)?;
                for update in &value.allowed_anchor_updates {
                    e.array(3)?
                        .u8(pool(update.pool))?
                        .u32(update.action_index)?
                        .bytes(&update.nullifier)?;
                }
                e.bytes(&approved.approval_record_digest)?;
            }
        }
        Ok(())
    }

    let mut e = minicbor::Encoder::new(Vec::new());
    let result: Result<(), CborError> = (|| {
        e.array(if review.schema_version == 3 { 22 } else { 21 })?
            .bytes(&review.request_id)?
            .bytes(&review.request_digest)?
            .u8(network(review.network))?
            .bytes(&review.account_commitment)?
            .u32(review.transaction_version)?
            .u32(review.consensus_branch_id)?
            .u32(review.expiry_height)?;
        encode_scope(&mut e, &review.scope)?;
        e.bytes(&review.effect_hash)?
            .bytes(&review.shielded_sighash)?;

        e.array(review.inputs.len() as u64)?;
        for input in &review.inputs {
            e.array(if input.address_source == AddressSourceV2::Standard {
                6
            } else {
                7
            })?
            .u8(pool(input.pool))?
            .u32(input.action_index)?
            .u64(input.value_zat)?
            .bytes(&input.nullifier)?
            .bytes(&input.randomized_key)?
            .u8(input_auth(input.authorization))?;
            if input.address_source != AddressSourceV2::Standard {
                e.str(input.address_source.as_str())?;
            }
        }

        let canonical_output_count = review
            .outputs
            .iter()
            .filter(|output| output.pool == ReviewPoolV2::Transparent || output.amount_zat != 0)
            .count();
        e.array(canonical_output_count as u64)?;
        for output in review
            .outputs
            .iter()
            .filter(|output| output.pool == ReviewPoolV2::Transparent || output.amount_zat != 0)
        {
            e.array(10)?
                .u8(pool(output.pool))?
                .u32(output.action_index)?
                .u8(output_role(output.role))?
                .u8(address_kind(output.address_kind))?
                .u8(receiver_kind(output.receiver_kind))?
                .str(&output.address)?
                .bytes(&output.receiver)?
                .u64(output.amount_zat)?;
            match &output.memo {
                Some(memo) => {
                    e.bytes(memo)?;
                }
                None => {
                    e.null()?;
                }
            }
            e.u8(memo_kind(output.memo_kind))?;
        }

        e.array(review.pool_balances.len() as u64)?;
        for balance in &review.pool_balances {
            e.array(4)?
                .u8(pool(balance.pool))?
                .u64(balance.input_zat)?
                .u64(balance.output_zat)?
                .i64(balance.net_zat.try_into().expect("MAX_MONEY fits i64"))?;
        }
        e.u64(review.fee_zat)?
            .u64(review.conventional_fee_zat)?
            .u64(review.fee_overpay_zat)?
            .u64(review.external_payment_zat)?
            .u64(review.external_debit_zat)?;

        e.array(review.required_signatures.len() as u64)?;
        for signature in &review.required_signatures {
            e.array(2)?
                .u8(pool(signature.pool))?
                .u32(signature.action_index)?;
        }
        e.array(review.action_counts.len() as u64)?;
        for count in &review.action_counts {
            e.array(2)?.u8(pool(count.pool))?.u32(count.actions)?;
        }
        e.array(4)?
            .u32(review.resource_usage.signer_pczt_bytes)?
            .u32(review.resource_usage.total_actions)?
            .u32(review.resource_usage.required_signatures)?
            .u32(review.resource_usage.review_cbor_bytes)?;
        if review.schema_version == 3 {
            e.array(review.transparent_inputs.len() as u64)?;
            for input in &review.transparent_inputs {
                use crate::transparent_inputs::TransparentInputScope;
                e.array(9)?
                    .u32(input.action_index)?
                    .bytes(&input.prevout_txid)?
                    .u32(input.prevout_index)?
                    .u64(input.value_zat)?
                    .bytes(&input.pubkey)?
                    .u8(match input.scope {
                        TransparentInputScope::External => 0,
                        TransparentInputScope::Internal => 1,
                        TransparentInputScope::Ephemeral => 2,
                    })?
                    .u32(input.child_index)?
                    .u8(input.sighash_type)?
                    .bytes(&input.sighash)?;
            }
        }
        Ok(())
    })();
    result.map_err(|e| SpendError::ReviewEncoding(e.to_string()))?;
    Ok(e.into_writer())
}

#[derive(Debug, Error, PartialEq, Eq)]
pub enum SpendError {
    #[error("transparent input or ownership validation failed: {0}")]
    TransparentInput(String),
    #[error("invalid policy field: {0}")]
    InvalidPolicy(&'static str),
    #[error("signer PCZT exceeds the byte budget: {0}")]
    ResourceBytes(String),
    #[error("signer PCZT exceeds the collection allocation budget")]
    ResourceCollections,
    #[error("online proven PCZT exceeds the separate host allocation budget")]
    OnlineProvenResourceBytes,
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
    #[error("NU7 transaction expires before this network activates NU7")]
    ConsensusBranchExpiry,
    #[error("network mismatch")]
    NetworkMismatch,
    #[error("account mismatch")]
    AccountMismatch,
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
    #[error("dependent operation authority is incomplete")]
    MissingDependentAuthority,
    #[error("dependent spend authorization is not enabled in the production policy")]
    DependentNotEnabled,
    #[error("dependent spend authorization requires a V6 transaction")]
    DependentRequiresV6,
    #[error("deferred transaction differs from its approved effects or sighash")]
    DeferredMutation,
    #[error("dependent anchor-update authority does not match the exact required spends")]
    DependentAuthorityMismatch,
    #[error("seed does not match the paired account")]
    SeedMismatch,
    #[error("signature generation failed: {0}")]
    Signing(String),
    #[error("signature missing at {pool:?} action {action_index}")]
    MissingSignature {
        pool: ReviewPoolV2,
        action_index: u32,
    },
    #[error("review encoding failed: {0}")]
    ReviewEncoding(String),
    #[error("protocol error: {0}")]
    Protocol(String),
}

#[cfg(test)]
mod tests {
    fn transparent_output_with_classification(
        classification: TransparentOutputClassification,
    ) -> ReviewedTransparentOutput {
        ReviewedTransparentOutput {
            action_index: 0,
            value_zat: 1,
            script_pubkey: vec![0x51],
            classification,
        }
    }

    #[test]
    fn transparent_change_warning_is_internal_only_and_strictly_above_threshold() {
        use crate::transparent_inputs::TransparentInputScope;

        for (child_index, expected) in [(999, false), (1_000, false), (1_001, true)] {
            let output = transparent_output_with_classification(
                TransparentOutputClassification::VerifiedChange {
                    pubkey: [0x02; 33],
                    scope: TransparentInputScope::Internal,
                    child_index,
                },
            );
            assert_eq!(transparent_change_index_unusual(&output), expected);
        }

        let maximum = transparent_output_with_classification(
            TransparentOutputClassification::VerifiedChange {
                pubkey: [0x02; 33],
                scope: TransparentInputScope::Internal,
                child_index: 0x7fff_ffff,
            },
        );
        assert!(transparent_change_index_unusual(&maximum));

        for classification in [
            TransparentOutputClassification::OwnedExternal {
                pubkey: [0x02; 33],
                child_index: 1_001,
            },
            TransparentOutputClassification::VerifiedChange {
                pubkey: [0x02; 33],
                scope: TransparentInputScope::Ephemeral,
                child_index: 1_001,
            },
            TransparentOutputClassification::External,
        ] {
            let output = transparent_output_with_classification(classification);
            assert!(!transparent_change_index_unusual(&output));
        }
    }

    #[test]
    fn validated_spend_pczt_uses_movable_zeroizing_ownership() {
        let validated = fixture("ordinary-zero-change");
        let cloned: Zeroizing<Vec<u8>> = validated.exact_pczt.clone();
        assert_eq!(&cloned[..], &validated.exact_pczt[..]);
        let moved: Zeroizing<Vec<u8>> = validated.exact_pczt;
        assert!(!moved.is_empty());
    }

    #[test]
    fn spend_signing_still_rejects_an_invalid_seed() {
        let validated = fixture("ordinary-zero-change");
        assert!(sign_operation_member(validated, &[0]).is_err());
    }

    #[test]
    fn spend_fresh_revalidation_and_signing_still_succeed() {
        let validated = fixture("ordinary-zero-change");
        let result = sign_operation_member(validated, &SEED).unwrap();
        assert!(!result.signatures.is_empty());
        assert_eq!(result.signatures.capacity(), result.signatures.len());
    }
    use super::*;
    use crate::MAX_REVIEW_ADDRESS_BYTES;
    use serde_json::Value;
    use zcash_protocol::consensus::Parameters as _;

    const SEED: [u8; 32] = [0; 32];

    #[test]
    fn bounded_preflight_distinguishes_malformed_pczt_from_resource_limits() {
        let policy = SpendPolicyV2::provisional(NetworkId::Testnet);
        for bytes in [b"not a PCZT".as_slice(), b"PCZT\xff\xff\xff\xff".as_slice()] {
            assert!(matches!(
                preflight_spend_bytes(policy, bytes),
                Err(SpendError::Parse(_))
            ));
        }
        let oversized = vec![0; policy.max_signer_pczt_bytes + 1];
        assert!(matches!(
            preflight_spend_bytes(policy, &oversized),
            Err(SpendError::ResourceBytes(_))
        ));
        assert_eq!(
            spend_preflight_error(crate::Error::CollectionTooLarge),
            SpendError::ResourceCollections
        );
    }

    fn fixture_request(name: &str) -> (SigningRequest, AccountContext) {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fixtures/producer-contract")
            .join(name)
            .join("signer.pczt");
        let bytes = std::fs::read(path).unwrap();
        let account = AccountContext::from_synthetic_seed(NetworkId::Testnet, &SEED).unwrap();
        let request = SigningRequest::new(
            RequestId::new([0x42; 32]),
            NetworkId::Testnet,
            account.account_commitment,
            bytes,
        )
        .unwrap();
        (request, account)
    }

    fn fixture(name: &str) -> ValidatedSpendV2 {
        let (request, account) = fixture_request(name);
        validate_spend_v2(
            SpendPolicyV2::provisional(NetworkId::Testnet),
            &request,
            &account,
            SpendScopeV2::Single,
        )
        .unwrap()
    }

    #[test]
    fn fully_verified_zero_output_is_reviewed_without_blocking_signing() {
        let validated = fixture("ordinary-zero-change");
        assert!(
            validated
                .review()
                .outputs
                .iter()
                .any(|output| output.amount_zat == 0)
        );
        assert!(validated.review().opaque_zero_outputs.is_empty());
        assert!(validated.verified_facts().shielded_outputs().iter().any(
            |output| output.value_zat() == 0
                && output.receiver().is_none()
                && output.role().is_none()
        ));
        let result = sign_operation_member(validated, &SEED).unwrap();
        assert!(!result.signatures.is_empty());
    }

    fn zero_output_with_memo(memo: Value, omit_address: bool) -> (SigningRequest, AccountContext) {
        // Three real inputs, so changing an output does not invalidate any
        // preauthorized dummy signature in the public producer fixture.
        let (request, account) = fixture_request("ordinary-multi-input");
        let reviewed = validate_spend_v2(
            SpendPolicyV2::provisional(NetworkId::Testnet),
            &request,
            &account,
            SpendScopeV2::Single,
        )
        .unwrap();
        assert!(
            reviewed
                .review()
                .inputs
                .iter()
                .all(|input| input.authorization == InputAuthorizationV2::Required)
        );
        let external = reviewed
            .review()
            .outputs
            .iter()
            .find(|output| output.role == OutputRoleV2::ExternalPayment)
            .unwrap();
        let pool = match external.pool {
            ReviewPoolV2::Orchard => "orchard",
            ReviewPoolV2::Ironwood => "ironwood",
            _ => panic!("shielded fixture"),
        };
        let mut wire = serde_json::to_value(
            pczt::v2::Pczt::try_from(Pczt::parse(request.pczt()).unwrap()).unwrap(),
        )
        .unwrap();
        let magnitude = wire[pool]["value_sum"][0].as_u64().unwrap();
        let net = if wire[pool]["value_sum"][1].as_bool().unwrap() {
            -i128::from(magnitude)
        } else {
            i128::from(magnitude)
        } + i128::from(external.amount_zat);
        wire[pool]["value_sum"] = serde_json::json!([net.unsigned_abs() as u64, net < 0]);
        let action = &mut wire[pool]["actions"][external.action_index as usize];
        action["cv_net"] = Value::Null;
        let output = &mut action["output"];
        if omit_address {
            output["user_address"] = Value::Null;
        }
        output["value"] = serde_json::json!(0);
        output["cmx"] = Value::Null;
        output["enc_ciphertext"] = memo;
        let encoded = serde_json::from_value::<pczt::v2::Pczt>(wire)
            .unwrap()
            .serialize();
        (
            SigningRequest::new(
                request.request_id,
                request.network,
                request.account_commitment,
                encoded,
            )
            .unwrap(),
            account,
        )
    }

    #[test]
    fn zero_output_plaintext_without_user_address_is_rejected() {
        let message = b"Public test memo on a zero-valued output";
        let (request, account) = zero_output_with_memo(
            serde_json::json!({"MemoPlaintext": message.as_slice()}),
            true,
        );
        assert!(matches!(
            validate_spend_v2(SpendPolicyV2::provisional(NetworkId::Testnet), &request, &account, SpendScopeV2::Single),
            Err(SpendError::InvalidCommitment(reason)) if reason.contains("incomplete zero-output review")
        ));

        // The same non-empty memo with a verified address remains signable and
        // available to the existing zero-output recipient/memo renderer.
        let (request, account) = zero_output_with_memo(
            serde_json::json!({"MemoPlaintext": message.as_slice()}),
            false,
        );
        let validated = validate_spend_v2(
            SpendPolicyV2::provisional(NetworkId::Testnet),
            &request,
            &account,
            SpendScopeV2::Single,
        )
        .unwrap();
        let output = validated
            .review()
            .outputs
            .iter()
            .find(|o| {
                o.amount_zat == 0
                    && o.role == OutputRoleV2::ExternalPayment
                    && o.memo
                        .as_ref()
                        .is_some_and(|memo| memo.starts_with(message))
            })
            .unwrap();
        assert_eq!(output.memo_kind, SpendMemoKindV2::Text);
        let recipient = orchard::Address::from_raw_address_bytes(
            output.receiver.as_slice().try_into().unwrap(),
        )
        .unwrap();
        assert!(account.orchard_fvk.scope_for_address(&recipient).is_none());
        crate::verify_user_address(request.network, &output.address, &recipient).unwrap();
        assert_eq!(
            sign_operation_member(validated, &SEED)
                .unwrap()
                .signatures
                .len(),
            3
        );
    }

    #[test]
    fn zero_output_host_ciphertext_keeps_explicit_opaque_review() {
        let (request, account) =
            zero_output_with_memo(serde_json::json!({"Encrypted": vec![0x42u8; 580]}), true);
        let validated = validate_spend_v2(
            SpendPolicyV2::provisional(NetworkId::Testnet),
            &request,
            &account,
            SpendScopeV2::Single,
        )
        .unwrap();
        assert_eq!(
            validated
                .review()
                .opaque_zero_outputs
                .iter()
                .map(|v| v.count)
                .sum::<u32>(),
            2
        );
        // Actual compact signer input, not a post-signing/proven PCZT or a
        // fabricated review DTO, independently covers encrypted padding.
        let padding = fixture("preparation-fanout-0");
        assert_eq!(
            padding
                .review()
                .opaque_zero_outputs
                .iter()
                .map(|v| v.count)
                .sum::<u32>(),
            1
        );
        assert!(
            !sign_operation_member(padding, &SEED)
                .unwrap()
                .signatures
                .is_empty()
        );
        assert!(
            !sign_operation_member(validated, &SEED)
                .unwrap()
                .signatures
                .is_empty()
        );
    }

    #[test]
    fn empty_memo_without_user_address_keeps_padding_behavior() {
        let (request, account) =
            zero_output_with_memo(serde_json::json!({"MemoPlaintext": [0xf6]}), true);
        let validated = validate_spend_v2(
            SpendPolicyV2::provisional(NetworkId::Testnet),
            &request,
            &account,
            SpendScopeV2::Single,
        )
        .unwrap();
        assert_eq!(
            validated
                .review()
                .opaque_zero_outputs
                .iter()
                .map(|v| v.count)
                .sum::<u32>(),
            2
        );
        assert_eq!(
            sign_operation_member(validated, &SEED)
                .unwrap()
                .signatures
                .len(),
            3
        );
    }

    #[test]
    fn normal_payment_without_expiry_remains_signable() {
        let (request, account) = fixture_request("ordinary-multi-input");
        let mut wire = serde_json::to_value(
            pczt::v2::Pczt::try_from(Pczt::parse(request.pczt()).unwrap()).unwrap(),
        )
        .unwrap();
        wire["global"]["expiry_height"] = serde_json::json!(0);
        let bytes = serde_json::from_value::<pczt::v2::Pczt>(wire)
            .unwrap()
            .serialize();
        let request = SigningRequest::new(
            request.request_id,
            request.network,
            request.account_commitment,
            bytes,
        )
        .unwrap();
        let validated = validate_spend_v2(
            SpendPolicyV2::provisional(NetworkId::Testnet),
            &request,
            &account,
            SpendScopeV2::Single,
        )
        .unwrap();
        assert_eq!(validated.review().expiry_height, 0);
        assert_eq!(
            sign_operation_member(validated, &SEED)
                .unwrap()
                .signatures
                .len(),
            3
        );
    }

    fn canonical_addresses_around_review_limit(
        network: NetworkId,
        receiver: &[u8],
    ) -> (String, String) {
        use zcash_address::unified::{Address, Encoding, Receiver};

        let orchard: [u8; 43] = receiver.try_into().unwrap();
        let mut within = None;
        for unknown_bytes in 0..MAX_REVIEW_ADDRESS_BYTES {
            let address = Address::try_from_items(vec![
                Receiver::Orchard(orchard),
                Receiver::Unknown {
                    typecode: 16,
                    data: vec![0x42; unknown_bytes],
                },
            ])
            .unwrap()
            .encode(&network_params(network).network_type());
            if address.len() <= MAX_REVIEW_ADDRESS_BYTES {
                within = Some(address);
            } else {
                return (within.unwrap(), address);
            }
        }
        panic!("canonical UA family did not cross the review-address limit")
    }

    fn replace_external_address(
        source: &ValidatedSpendV2,
        external: &SpendOutputV2,
        address: String,
    ) -> SigningRequest {
        let wire: pczt::v2::Pczt = postcard::from_bytes(&source.exact_pczt[8..]).unwrap();
        let mut json = serde_json::to_value(wire).unwrap();
        let pool = match external.pool {
            ReviewPoolV2::Orchard => "orchard",
            ReviewPoolV2::Ironwood => "ironwood",
            _ => unreachable!(),
        };
        json[pool]["actions"][external.action_index as usize]["output"]["user_address"] =
            serde_json::json!(address);
        let wire: pczt::v2::Pczt = serde_json::from_value(json).unwrap();
        SigningRequest::new(
            source.request_id,
            source.policy.network,
            source.account_commitment,
            wire.serialize(),
        )
        .unwrap()
    }

    fn decode_hash(value: &str) -> [u8; 32] {
        assert_eq!(value.len(), 64);
        let mut decoded = [0; 32];
        for (index, byte) in decoded.iter_mut().enumerate() {
            *byte = u8::from_str_radix(&value[index * 2..index * 2 + 2], 16).unwrap();
        }
        decoded
    }

    fn approve_test(plan: DependentSpendPlanV2) -> ApprovedDependentScopeV2 {
        ApprovedDependentScopeV2::from_trusted_record(plan, [0xa5; 32]).unwrap()
    }

    fn synthetic_dependent_scope(
        manifest_bytes: &[u8],
        manifest: &Value,
        preview: &ValidatedSpendV2,
    ) -> SpendScopeV2 {
        let details = &manifest["details"];
        let mut parent_effect_hashes = details["parents"]
            .as_array()
            .into_iter()
            .flatten()
            .map(|value| decode_hash(value.as_str().unwrap()))
            .collect::<Vec<_>>();
        if parent_effect_hashes.is_empty()
            && let Some(parent) = details["parent_txid"].as_str()
        {
            parent_effect_hashes.push(decode_hash(parent));
        }
        assert!(!parent_effect_hashes.is_empty());
        let mut operation_hasher = Sha256::new();
        operation_hasher.update(b"synthetic-fixture-dependent-authority/v1");
        operation_hasher.update(manifest_bytes);
        let original_details = manifest["details"]["original_fixture"]
            .as_str()
            .map(|name| {
                let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                    .join("../../fixtures/producer-contract")
                    .join(name)
                    .join("manifest.json");
                serde_json::from_slice::<Value>(&std::fs::read(path).unwrap()).unwrap()
            });
        let schedule_details = original_details
            .as_ref()
            .map(|value| &value["details"])
            .unwrap_or(details);
        SpendScopeV2::Dependent(approve_test(DependentSpendPlanV2 {
            // The frozen producer snapshot predates an operation-id wire field. This
            // test-only identity proves the SDK seam; production must supply its own
            // producer-authorized operation ID through the trusted native coordinator.
            operation_id: operation_hasher.finalize().into(),
            parent_effect_hashes,
            stage_index: details["stage_index"].as_u64().unwrap_or(0) as u32,
            part_index: details["part_index"].as_u64().unwrap_or(0) as u32,
            scheduled_height: schedule_details["scheduled_height"].as_u64().unwrap() as u32,
            target_height: schedule_details["target_height"].as_u64().unwrap() as u32,
            approved_effect_hash: *preview.effect_hash(),
            approved_sighash: *preview.shielded_sighash(),
            allowed_anchor_updates: preview
                .review()
                .inputs
                .iter()
                .filter(|input| input.authorization == InputAuthorizationV2::Required)
                .map(|input| DeferredAnchorUpdateV2 {
                    pool: input.pool,
                    action_index: input.action_index,
                    nullifier: input.nullifier,
                })
                .collect(),
        }))
    }

    fn verify_resolved_signer_binding(name: &str, validated: &ValidatedSpendV2) {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fixtures/producer-contract")
            .join(name)
            .join("resolved-signer.pczt");
        let mut pczt = Pczt::parse(&std::fs::read(path).unwrap()).unwrap();
        pczt.resolve_fields().unwrap();
        let signer = Signer::new(pczt).unwrap();
        assert_eq!(signer.shielded_sighash(), *validated.shielded_sighash());
    }

    #[test]
    fn validates_fixed_anchor_producer_shapes() {
        for name in [
            "maximum-no-change",
            "ordinary-zero-change",
            "ordinary-positive-change",
            "ordinary-four-change",
            "ordinary-self-payment",
            "ordinary-multi-input",
            "v5-orchard-to-transparent",
            "v6-ironwood-to-transparent",
            "v6-both-input-pools",
            "immediate-migration-1-inputs",
            "immediate-migration-16-inputs",
            "immediate-migration-17-inputs",
            "preparation-consolidation-0",
            "preparation-consolidation-1",
            "preparation-fanout-0",
            "preparation-multi-stage-0",
        ] {
            let validated = fixture(name);
            assert_eq!(validated.review.schema_version, 2, "{name}");
        }
    }

    #[test]
    fn keeps_signer_and_online_proven_byte_budgets_separate() {
        let policy = OnlineProverPolicyV2::provisional();
        let largest_proven = std::fs::read(
            std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../../fixtures/producer-contract/immediate-migration-17-inputs/proven.pczt"),
        )
        .unwrap();
        assert!(largest_proven.len() > PROVISIONAL_MAX_SIGNER_PCZT_BYTES);
        policy
            .validate_proven_pczt_size(largest_proven.len())
            .unwrap();
        assert_eq!(
            policy.validate_proven_pczt_size(policy.max_proven_pczt_bytes + 1),
            Err(SpendError::OnlineProvenResourceBytes)
        );
    }

    #[test]
    fn schema_two_review_hash_has_a_golden_value() {
        let review = fixture("ordinary-positive-change");
        let encoded = encode_review_cbor(review.review()).unwrap();
        assert_eq!(encoded[0], 0x95); // fixed array(21), without a schema-version element
        crate::current_account_binding_vectors::assert_vector("spend-review-cbor", &encoded);
        crate::current_account_binding_vectors::assert_vector(
            "spend-review-cbor-sha256",
            &Sha256::digest(&encoded),
        );
        crate::current_account_binding_vectors::assert_vector(
            "spend-review-hash",
            review.review_hash().as_bytes(),
        );
        let mut enriched = review.review().clone();
        let input = enriched
            .inputs
            .iter()
            .position(|input| input.authorization == InputAuthorizationV2::Required)
            .unwrap();
        enriched.inputs[input].address_source = AddressSourceV2::OneTime;
        let one_time = encode_review_cbor(&enriched).unwrap();
        let one_time_hash = hash_review(&enriched).unwrap();
        assert_ne!(one_time_hash, *review.review_hash().as_bytes());
        assert_ne!(one_time, encoded);
        enriched.inputs[input].address_source = AddressSourceV2::Refund;
        let refund = encode_review_cbor(&enriched).unwrap();
        let refund_hash = hash_review(&enriched).unwrap();
        assert_ne!(refund_hash, one_time_hash);
        assert_ne!(refund_hash, *review.review_hash().as_bytes());
        assert_ne!(refund, encoded);
        assert_ne!(refund, one_time);
        enriched.inputs[input].address_source = AddressSourceV2::Standard;
        assert_eq!(encode_review_cbor(&enriched).unwrap(), encoded);

        let mut display_only = review.review().clone();
        let mut zero_output = display_only.outputs[0].clone();
        zero_output.amount_zat = 0;
        display_only.outputs.push(zero_output);
        display_only
            .opaque_zero_outputs
            .push(OpaqueZeroOutputCountV2 {
                pool: ReviewPoolV2::Orchard,
                count: 1,
            });
        display_only.change_index_unusual = true;
        assert_eq!(encode_review_cbor(&display_only).unwrap(), encoded);
        assert_eq!(
            hash_review(&display_only).unwrap(),
            *review.review_hash().as_bytes()
        );

        let mut transparent_zero = display_only.outputs[0].clone();
        transparent_zero.pool = ReviewPoolV2::Transparent;
        transparent_zero.amount_zat = 0;
        display_only.outputs.push(transparent_zero);
        assert_ne!(encode_review_cbor(&display_only).unwrap(), encoded);
        assert_ne!(
            hash_review(&display_only).unwrap(),
            *review.review_hash().as_bytes(),
            "transparent zero-value outputs were already part of the frozen v1 preimage",
        );

        display_only.schema_version = 3;
        assert_eq!(encode_review_cbor(&display_only).unwrap()[0], 0x96); // fixed array(22)
    }

    #[test]
    fn zip317_revision_zero_is_a_fixed_comparison_without_fee_admission() {
        assert_eq!(conventional_fee(0).unwrap(), 10_000);
        assert_eq!(conventional_fee(18).unwrap(), 90_000);
        assert_eq!(conventional_fee(usize::MAX), Err(SpendError::Overflow));
        assert_eq!(zip317_rev0_fee(0), 10_000);
        assert_eq!(zip317_rev0_fee(18), 90_000);
        for (actual, standard, surplus, warning) in [
            (0u64, 10_000u64, 0u64, false),
            (2_000, 10_000, 0, false),
            (10_000, 10_000, 0, false),
            (15_001, 10_000, 5_001, true),
        ] {
            assert_eq!(actual.saturating_sub(standard), surplus);
            assert_eq!(fee_above_zip317_rev0(actual, 2), warning);
        }
    }

    #[cfg(feature = "native-vault")]
    #[test]
    fn refuses_sapling_outputs_without_a_positive_owned_sapling_source() {
        let (request, account) = fixture_request("v5-orchard-to-sapling");
        assert!(matches!(
            validate_spend_v2(
                SpendPolicyV2::provisional(NetworkId::Testnet),
                &request,
                &account,
                SpendScopeV2::Single,
            ),
            Err(SpendError::SaplingNewFunds)
        ));

        let mut pczt = Pczt::parse(request.pczt()).unwrap();
        pczt = pczt::roles::redactor::Redactor::new(pczt)
            .redact_sapling_with(|mut bundle| {
                bundle.redact_outputs(|mut output| output.clear_value());
            })
            .finish();
        let incomplete = SigningRequest::new(
            RequestId::new([0x43; 32]),
            NetworkId::Testnet,
            account.account_commitment(),
            pczt.serialize().unwrap(),
        )
        .unwrap();
        assert!(matches!(
            validate_spend_v2(
                SpendPolicyV2::provisional(NetworkId::Testnet),
                &incomplete,
                &account,
                SpendScopeV2::Single,
            ),
            Err(SpendError::SaplingNewFunds)
        ));
    }

    #[test]
    fn review_items_and_canonical_bytes_have_independent_bounds() {
        let (request, account) = fixture_request("ordinary-positive-change");
        let mut item_policy = SpendPolicyV2::provisional(NetworkId::Testnet);
        item_policy.max_review_items = 1;
        assert_eq!(
            validate_spend_v2(item_policy, &request, &account, SpendScopeV2::Single,)
                .err()
                .expect("review item bound must fail"),
            SpendError::ResourceReviewItems
        );

        let mut byte_policy = SpendPolicyV2::provisional(NetworkId::Testnet);
        byte_policy.max_review_cbor_bytes = 1;
        assert_eq!(
            validate_spend_v2(byte_policy, &request, &account, SpendScopeV2::Single,)
                .err()
                .expect("review byte bound must fail"),
            SpendError::ResourceReviewBytes
        );
    }

    #[test]
    fn dependent_scope_is_production_disabled_and_v6_only() {
        for (name, expected) in [
            (
                "scheduled-child-direct-canonical-0-after-anchor-update",
                SpendError::DependentNotEnabled,
            ),
            ("v5-orchard-to-transparent", SpendError::DependentRequiresV6),
        ] {
            let (request, account) = fixture_request(name);
            let preview = validate_spend_v2(
                SpendPolicyV2::provisional(NetworkId::Testnet),
                &request,
                &account,
                SpendScopeV2::Single,
            )
            .unwrap();
            let plan = DependentSpendPlanV2 {
                operation_id: [7; 32],
                parent_effect_hashes: vec![[8; 32]],
                stage_index: 0,
                part_index: 0,
                scheduled_height: 4_134_020,
                target_height: 4_134_011,
                approved_effect_hash: *preview.effect_hash(),
                approved_sighash: *preview.shielded_sighash(),
                allowed_anchor_updates: preview
                    .review()
                    .inputs
                    .iter()
                    .filter(|input| input.authorization == InputAuthorizationV2::Required)
                    .map(|input| DeferredAnchorUpdateV2 {
                        pool: input.pool,
                        action_index: input.action_index,
                        nullifier: input.nullifier,
                    })
                    .collect(),
            };
            let policy = if expected == SpendError::DependentNotEnabled {
                SpendPolicyV2::provisional(NetworkId::Testnet)
            } else {
                SpendPolicyV2::provisional(NetworkId::Testnet).with_test_dependent_authority()
            };
            assert_eq!(
                validate_spend_v2(
                    policy,
                    &request,
                    &account,
                    SpendScopeV2::Dependent(approve_test(plan)),
                )
                .err()
                .expect("dependent scope must be rejected"),
                expected,
                "{name}"
            );
        }
    }

    #[test]
    fn validates_and_signs_all_frozen_producer_shapes_under_explicit_scope() {
        let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fixtures/producer-contract");
        let mut directories = std::fs::read_dir(root)
            .unwrap()
            .map(|entry| entry.unwrap().path())
            .filter(|path| path.is_dir())
            .collect::<Vec<_>>();
        directories.sort();
        assert_eq!(directories.len(), 98);

        let mut final_txids = 0;
        let mut rejected_sapling = 0;
        for directory in directories {
            let name = directory.file_name().unwrap().to_str().unwrap();
            let manifest_bytes = std::fs::read(directory.join("manifest.json")).unwrap();
            let manifest: Value = serde_json::from_slice(&manifest_bytes).unwrap();
            let (request, account) = fixture_request(name);
            let preview = match preflight_spend_v2(
                SpendPolicyV2::provisional(NetworkId::Testnet),
                request.clone(),
            )
            .and_then(|preflight| preflight.validate(&account))
            {
                Ok(preview) => preview,
                Err(SpendError::SaplingNewFunds) => {
                    rejected_sapling += 1;
                    continue;
                }
                Err(error) => panic!("{name}: keyless preview failed: {error}"),
            };
            let scope = if manifest["details"]["deferred"].as_bool().unwrap_or(false) {
                synthetic_dependent_scope(&manifest_bytes, &manifest, &preview)
            } else {
                SpendScopeV2::Single
            };
            let policy = if matches!(scope, SpendScopeV2::Dependent(_)) {
                SpendPolicyV2::provisional(NetworkId::Testnet).with_test_dependent_authority()
            } else {
                SpendPolicyV2::provisional(NetworkId::Testnet)
            };
            let validated = validate_spend_v2(policy, &request, &account, scope)
                .unwrap_or_else(|error| panic!("{name}: validation failed: {error}"));
            assert_eq!(
                validated.required_signatures().len() as u64,
                manifest["total_required_signatures"].as_u64().unwrap(),
                "{name}"
            );
            verify_resolved_signer_binding(name, &validated);
            let response = sign_spend_v2(validated.authorize_for_test(), &SEED)
                .unwrap_or_else(|error| panic!("{name}: signing failed: {error}"));
            assert_eq!(
                response.signatures.len() as u64,
                manifest["total_required_signatures"].as_u64().unwrap(),
                "{name}"
            );

            if let Some(expected) = manifest["final_txid"].as_str() {
                final_txids += 1;
                let expected = decode_hash(expected);
                let preview = fixture(name);
                assert!(
                    expected == *preview.effect_hash()
                        || expected
                            .into_iter()
                            .rev()
                            .eq(preview.effect_hash().iter().copied()),
                    "{name}: effect hash differs from final txid"
                );
            }
        }
        assert_eq!(final_txids, 19);
        assert_eq!(rejected_sapling, 2);
    }

    #[test]
    fn signs_both_pools_with_the_exact_required_set() {
        let validated = fixture("v6-both-input-pools");
        assert_eq!(validated.required_signatures().len(), 3);
        let response = sign_spend_v2(validated.authorize_for_test(), &SEED).unwrap();
        assert_eq!(response.signatures.len(), 3);
        assert!(
            response
                .signatures
                .iter()
                .any(|sig| sig.pool == PoolId::Orchard)
        );
        assert!(
            response
                .signatures
                .iter()
                .any(|sig| sig.pool == PoolId::Ironwood)
        );
    }

    #[test]
    fn distinguishes_owned_zero_spends_from_preauthorized_dummies() {
        let owned_zero = fixture("preparation-consolidation-0");
        assert!(owned_zero.review.inputs.iter().any(|input| {
            input.value_zat == 0 && input.authorization == InputAuthorizationV2::Required
        }));
        let padded = fixture("v6-both-input-pools");
        assert!(padded.review.inputs.iter().any(|input| {
            input.value_zat == 0 && input.authorization == InputAuthorizationV2::PreauthorizedDummy
        }));
    }

    #[test]
    fn captures_verified_shielded_fact_associations_without_padding_edges() {
        let ordinary = fixture("ordinary-positive-change");
        let facts = ordinary.verified_facts();
        assert_eq!(facts.effect_hash, *ordinary.effect_hash());
        assert_eq!(facts.shielded_sighash, *ordinary.shielded_sighash());

        for fact in &facts.shielded_inputs {
            let reviewed = ordinary
                .review()
                .inputs
                .iter()
                .find(|input| {
                    input.pool == fact.pool
                        && input.action_index == fact.action_index
                        && input.authorization == InputAuthorizationV2::Required
                })
                .expect("every input fact is tied to one required reviewed input");
            assert_eq!(fact.value_zat, reviewed.value_zat);
            assert_eq!(fact.nullifier, reviewed.nullifier);
            assert_ne!(fact.recipient, [0; 43]);
            assert_ne!(fact.note_commitment, [0; 32]);
        }

        for output in ordinary
            .review()
            .outputs
            .iter()
            .filter(|output| output.pool != ReviewPoolV2::Transparent)
        {
            let fact = facts
                .shielded_outputs
                .iter()
                .find(|fact| fact.pool == output.pool && fact.action_index == output.action_index)
                .expect("every positive reviewed output retains its verified commitment");
            assert_eq!(fact.value_zat, output.amount_zat);
            assert_eq!(fact.receiver.as_ref().unwrap().as_slice(), output.receiver);
            assert_eq!(fact.role, Some(output.role));
            assert_ne!(fact.note_commitment, [0; 32]);
        }

        let padded = fixture("v6-both-input-pools");
        let padding_outputs = padded
            .verified_facts()
            .shielded_outputs
            .iter()
            .filter(|output| output.value_zat == 0)
            .collect::<Vec<_>>();
        assert!(!padding_outputs.is_empty());
        assert!(
            padding_outputs
                .iter()
                .all(|output| output.receiver.is_none() && output.role.is_none())
        );
        assert!(padded.review().inputs.iter().any(|input| {
            input.authorization == InputAuthorizationV2::PreauthorizedDummy
                && !padded
                    .verified_facts()
                    .shielded_inputs
                    .iter()
                    .any(|fact| fact.pool == input.pool && fact.action_index == input.action_index)
        }));

        let owned_zero = fixture("preparation-consolidation-0");
        assert!(
            owned_zero
                .verified_facts()
                .shielded_inputs
                .iter()
                .any(|fact| {
                    fact.value_zat == 0
                        && owned_zero.review().inputs.iter().any(|input| {
                            input.pool == fact.pool
                                && input.action_index == fact.action_index
                                && input.authorization == InputAuthorizationV2::Required
                        })
                })
        );
    }

    #[test]
    fn reports_no_change_and_all_change_outputs_without_relabeling_self_payment() {
        let no_change = fixture("maximum-no-change");
        assert!(
            !no_change
                .review
                .outputs
                .iter()
                .any(|output| output.role == OutputRoleV2::OwnedInternal)
        );
        let multiple = fixture("ordinary-four-change");
        assert_eq!(
            multiple
                .review
                .outputs
                .iter()
                .filter(|output| output.role == OutputRoleV2::OwnedInternal)
                .count(),
            4
        );
        let self_payment = fixture("ordinary-self-payment");
        assert!(
            self_payment
                .review
                .outputs
                .iter()
                .any(|output| output.role == OutputRoleV2::OwnedExternalPayment)
        );
    }

    #[test]
    fn dependent_scope_requires_complete_immutable_authority() {
        let base = fixture("scheduled-child-multi-stage-0-after-anchor-update");
        let mut plan = DependentSpendPlanV2 {
            operation_id: [0; 32],
            parent_effect_hashes: vec![[1; 32]],
            stage_index: 1,
            part_index: 0,
            scheduled_height: 4_134_010,
            target_height: 4_134_011,
            approved_effect_hash: *base.effect_hash(),
            approved_sighash: *base.shielded_sighash(),
            allowed_anchor_updates: vec![DeferredAnchorUpdateV2 {
                pool: ReviewPoolV2::Orchard,
                action_index: 0,
                nullifier: base.review.inputs[0].nullifier,
            }],
        };
        assert_eq!(
            validate_scope(
                SpendPolicyV2::provisional(NetworkId::Testnet).with_test_dependent_authority(),
                &SpendScopeV2::Dependent(approve_test(plan.clone())),
                *base.effect_hash(),
                *base.shielded_sighash(),
                &base.review.inputs,
            ),
            Err(SpendError::MissingDependentAuthority)
        );
        plan.operation_id = [9; 32];
        validate_scope(
            SpendPolicyV2::provisional(NetworkId::Testnet).with_test_dependent_authority(),
            &SpendScopeV2::Dependent(approve_test(plan.clone())),
            *base.effect_hash(),
            *base.shielded_sighash(),
            &base.review.inputs,
        )
        .unwrap();
        plan.approved_sighash[0] ^= 1;
        assert_eq!(
            validate_scope(
                SpendPolicyV2::provisional(NetworkId::Testnet).with_test_dependent_authority(),
                &SpendScopeV2::Dependent(approve_test(plan)),
                *base.effect_hash(),
                *base.shielded_sighash(),
                &base.review.inputs,
            ),
            Err(SpendError::DeferredMutation)
        );
    }

    #[test]
    fn rejects_foreign_spends_and_duplicate_actions() {
        let (original, _) = fixture_request("v6-both-input-pools");
        let foreign = AccountContext::from_synthetic_seed(NetworkId::Testnet, &[7; 32]).unwrap();
        let foreign_request = SigningRequest::new(
            original.request_id,
            NetworkId::Testnet,
            foreign.account_commitment,
            original.pczt().to_vec(),
        )
        .unwrap();
        assert!(matches!(
            validate_spend_v2(
                SpendPolicyV2::provisional(NetworkId::Testnet),
                &foreign_request,
                &foreign,
                SpendScopeV2::Single,
            ),
            Err(SpendError::InvalidCommitment(_))
        ));

        let (request, account) = fixture_request("v6-both-input-pools");
        let wire: pczt::v2::Pczt = postcard::from_bytes(&request.pczt()[8..]).unwrap();
        let mut json = serde_json::to_value(wire).unwrap();
        let actions = json["orchard"]["actions"].as_array_mut().unwrap();
        actions.push(actions[0].clone());
        let duplicated: pczt::v2::Pczt = serde_json::from_value(json).unwrap();
        let duplicated_request = SigningRequest::new(
            request.request_id,
            request.network,
            request.account_commitment,
            duplicated.serialize(),
        )
        .unwrap();
        assert!(
            validate_spend_v2(
                SpendPolicyV2::provisional(NetworkId::Testnet),
                &duplicated_request,
                &account,
                SpendScopeV2::Single,
            )
            .is_err()
        );
    }

    #[test]
    fn rejects_output_address_substitution() {
        let source = fixture("ordinary-positive-change");
        let wrong_address = fixture("ordinary-self-payment")
            .review
            .outputs
            .iter()
            .find(|output| output.role == OutputRoleV2::OwnedExternalPayment)
            .unwrap()
            .address
            .clone();
        let external = source
            .review
            .outputs
            .iter()
            .find(|output| output.role == OutputRoleV2::ExternalPayment)
            .unwrap();
        let pczt = Pczt::parse(&source.exact_pczt).unwrap();
        let updater = pczt::roles::updater::Updater::new(pczt);
        let updater = match external.pool {
            ReviewPoolV2::Orchard => updater.update_orchard_with(|mut bundle| {
                bundle.update_action_with(external.action_index as usize, |mut action| {
                    action.set_output_user_address(wrong_address.clone());
                    Ok(())
                })
            }),
            ReviewPoolV2::Ironwood => updater.update_ironwood_with(|mut bundle| {
                bundle.update_action_with(external.action_index as usize, |mut action| {
                    action.set_output_user_address(wrong_address);
                    Ok(())
                })
            }),
            _ => unreachable!(),
        }
        .unwrap();
        let mutated = updater.finish().serialize().unwrap();
        let request = SigningRequest::new(
            source.request_id,
            source.policy.network,
            source.account_commitment,
            mutated,
        )
        .unwrap();
        assert!(matches!(
            validate_spend_v2(
                source.policy,
                &request,
                &source.account,
                SpendScopeV2::Single,
            ),
            Err(SpendError::InvalidCommitment(_))
        ));
    }

    #[test]
    fn canonical_external_address_limit_is_typed_and_preserves_version_ordering() {
        let source = fixture("ordinary-positive-change");
        let external = source
            .review
            .outputs
            .iter()
            .find(|output| output.role == OutputRoleV2::ExternalPayment)
            .unwrap();
        let (within, over) = canonical_addresses_around_review_limit(
            source.policy.network,
            external.receiver.as_slice(),
        );
        assert!(within.len() <= MAX_REVIEW_ADDRESS_BYTES);
        assert!(over.len() > MAX_REVIEW_ADDRESS_BYTES);

        let accepted = replace_external_address(&source, external, within);
        validate_spend_v2(
            source.policy,
            &accepted,
            &source.account,
            SpendScopeV2::Single,
        )
        .unwrap();

        let rejected = replace_external_address(&source, external, over);
        assert!(matches!(
            validate_spend_v2(
                source.policy,
                &rejected,
                &source.account,
                SpendScopeV2::Single,
            ),
            Err(SpendError::ResourceAddress)
        ));

        let wire: pczt::v2::Pczt = postcard::from_bytes(&rejected.pczt()[8..]).unwrap();
        let mut json = serde_json::to_value(wire).unwrap();
        json["global"]["tx_version"] = serde_json::json!(4);
        let wire: pczt::v2::Pczt = serde_json::from_value(json).unwrap();
        let unsupported = SigningRequest::new(
            rejected.request_id,
            rejected.network,
            rejected.account_commitment,
            wire.serialize(),
        )
        .unwrap();
        assert!(matches!(
            validate_spend_v2(
                source.policy,
                &unsupported,
                &source.account,
                SpendScopeV2::Single,
            ),
            Err(SpendError::UnsupportedTransactionVersion)
        ));
    }

    #[test]
    fn signing_rejects_request_review_and_exact_set_substitution() {
        let mut request_substitution = fixture("ordinary-positive-change");
        request_substitution.exact_pczt = fixture("ordinary-zero-change").exact_pczt;
        assert_eq!(
            sign_spend_v2(request_substitution.authorize_for_test(), &SEED),
            Err(SpendError::ReviewBinding)
        );

        let mut omitted_zero_spend = fixture("preparation-consolidation-0");
        let zero_position = omitted_zero_spend
            .review
            .inputs
            .iter()
            .position(|input| {
                input.value_zat == 0 && input.authorization == InputAuthorizationV2::Required
            })
            .unwrap();
        let location = omitted_zero_spend
            .review
            .required_signatures
            .remove(zero_position);
        assert_eq!(location.action_index, zero_position as u32);
        assert_eq!(
            sign_spend_v2(omitted_zero_spend.authorize_for_test(), &SEED),
            Err(SpendError::ReviewBinding)
        );

        let mut changed_review = fixture("ordinary-positive-change");
        changed_review.review.outputs[0].amount_zat += 1;
        changed_review.review.fee_zat += 1;
        changed_review.review.required_signatures[0].pool = ReviewPoolV2::Ironwood;
        assert_eq!(
            sign_spend_v2(changed_review.authorize_for_test(), &SEED),
            Err(SpendError::ReviewBinding)
        );
    }

    #[test]
    fn dependent_authority_rejects_wrong_nullifier_and_effects() {
        let preview = fixture("scheduled-child-direct-canonical-0-after-anchor-update");
        let mut plan = DependentSpendPlanV2 {
            operation_id: [7; 32],
            parent_effect_hashes: vec![[8; 32]],
            stage_index: 0,
            part_index: 0,
            scheduled_height: 4_134_020,
            target_height: 4_134_011,
            approved_effect_hash: *preview.effect_hash(),
            approved_sighash: *preview.shielded_sighash(),
            allowed_anchor_updates: preview
                .review
                .inputs
                .iter()
                .filter(|input| input.authorization == InputAuthorizationV2::Required)
                .map(|input| DeferredAnchorUpdateV2 {
                    pool: input.pool,
                    action_index: input.action_index,
                    nullifier: input.nullifier,
                })
                .collect(),
        };
        plan.allowed_anchor_updates[0].nullifier[0] ^= 1;
        assert_eq!(
            validate_scope(
                SpendPolicyV2::provisional(NetworkId::Testnet).with_test_dependent_authority(),
                &SpendScopeV2::Dependent(approve_test(plan.clone())),
                *preview.effect_hash(),
                *preview.shielded_sighash(),
                &preview.review.inputs,
            ),
            Err(SpendError::DependentAuthorityMismatch)
        );
        plan.allowed_anchor_updates[0].nullifier = preview
            .review
            .inputs
            .iter()
            .find(|input| input.authorization == InputAuthorizationV2::Required)
            .unwrap()
            .nullifier;
        plan.approved_effect_hash[0] ^= 1;
        assert_eq!(
            validate_scope(
                SpendPolicyV2::provisional(NetworkId::Testnet).with_test_dependent_authority(),
                &SpendScopeV2::Dependent(approve_test(plan)),
                *preview.effect_hash(),
                *preview.shielded_sighash(),
                &preview.review.inputs,
            ),
            Err(SpendError::DeferredMutation)
        );
    }

    #[test]
    fn deferred_anchor_updates_preserve_effects_sighash_and_required_set() {
        for name in [
            "scheduled-child-consolidation-0",
            "scheduled-child-direct-canonical-0",
            "scheduled-child-fanout-0",
            "scheduled-child-multi-stage-0",
        ] {
            let before = fixture(name);
            let after = fixture(&format!("{name}-after-anchor-update"));
            assert_eq!(before.effect_hash(), after.effect_hash(), "{name}");
            assert_eq!(
                before.shielded_sighash(),
                after.shielded_sighash(),
                "{name}"
            );
            assert_eq!(
                before.required_signatures(),
                after.required_signatures(),
                "{name}"
            );
        }
    }
}
