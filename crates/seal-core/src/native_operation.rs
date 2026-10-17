//! Privileged operation ownership for direct native custody adapters.
//!
//! This module does not authenticate the user. The mobile owner checks its
//! original deadline and native lifecycle, and a trusted platform adapter must
//! obtain the borrowed bytes through the approved protected key-access operation.
//! Neither this surface nor its lease is exposed through the Dart JSON bridge.

use seal_protocol::{
    ContextSigningResponse, LinkedTexResponse, OperationDigest, ReviewHash, SigningResponse,
    TransparentOperationResponse,
};
use zeroize::Zeroize;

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
use crate::spend_v2::{ValidatedSpendV2, sign_context_spend_v2, sign_spend_v2};
use crate::transparent_operation::{ValidatedTransparentOperation, sign_transparent_operation};
use crate::{AuthorizedRequest, ValidatedRequest, sign_authorized};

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

/// A distinct one-use owner for a context-bound shared spend. Keeping this
/// separate prevents a kind-10 validation result from being completed through
/// the legacy kind-2/kind-3 response profile.
pub struct NativeContextSpendOperation {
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
        if validated.review_context_commitment().is_some() || !observed.matches(&validated) {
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

impl NativeContextSpendOperation {
    /// Begins only a context-bound validated request. Legacy validation results
    /// are consumed and rejected before a protected signing read begins.
    pub fn begin(
        validated: ValidatedSpendV2,
        observed: SpendReviewBinding,
    ) -> Result<Self, BeginError> {
        if validated.review_context_commitment().is_none() || !observed.matches(&validated) {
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

    /// Consumes the operation for every terminal outcome and can emit only the
    /// kind-11 response profile.
    pub(crate) fn finish(
        self,
        candidate: &[u8; 32],
        authenticated_bytes: &[u8],
    ) -> Result<ContextSigningResponse, FinishError> {
        if !self.matches_lease(candidate) {
            return Err(FinishError::LeaseMismatch);
        }
        sign_context_spend_v2(self.request.authorize_native(), authenticated_bytes)
            .map_err(|_| FinishError::SigningFailed)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::independent_batch::{IndependentBatchPolicy, validate_independent_batch_request};
    use crate::multiple_recipient::{
        MultipleRecipientPolicy, validate_multiple_recipient_signing_request,
    };
    use crate::spend_v2::{
        SpendPolicyV2, SpendScopeV2, validate_context_spend_v2, validate_spend_v2,
    };
    use crate::{AccountContext, Policy, validate_signing_request};
    use seal_protocol::{
        AccountCapabilities, AccountExport, AccountPairingEnvelopeV1, ContextSigningRequest,
        Message, NetworkId, RequestId, ReviewContextCapabilities, SaplingReviewContextV1,
        SeedFingerprint, SigningRequest,
    };
    use zcash_address::unified::{Encoding, Fvk, Ufvk};
    use zcash_keys::keys::UnifiedSpendingKey;
    use zcash_protocol::consensus::Parameters as _;
    use zip32::AccountId;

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

    fn reviewed_context_spend() -> crate::spend_v2::ValidatedSpendV2 {
        let bytes = std::fs::read(
            std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../../fixtures/producer-contract/v5-orchard-to-sapling/signer.pczt"),
        )
        .unwrap();
        let seed = [0; 32];
        let params = crate::network_params(NetworkId::Testnet);
        let usk = UnifiedSpendingKey::from_seed(&params, &seed, AccountId::ZERO).unwrap();
        let full = usk.to_unified_full_viewing_key();
        let orchard = full.orchard().unwrap();
        let transparent: [u8; 65] = full.transparent().unwrap().serialize().try_into().unwrap();
        let paired_ufvk = Ufvk::try_from_items(vec![
            Fvk::Orchard(orchard.to_bytes()),
            Fvk::P2pkh(transparent),
        ])
        .unwrap()
        .encode(&params.network_type());
        let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(&seed).unwrap();
        let base = AccountExport::new(
            NetworkId::Testnet,
            0,
            SeedFingerprint::new(fingerprint.to_bytes()),
            paired_ufvk,
            AccountCapabilities::new(AccountCapabilities::KNOWN_MASK).unwrap(),
        )
        .unwrap();
        let review_context = SaplingReviewContextV1::new(
            base.account_commitment,
            full.sapling().unwrap().to_bytes(),
            ReviewContextCapabilities::new(ReviewContextCapabilities::VERIFY_SAPLING_OUTPUTS_V1)
                .unwrap(),
        )
        .unwrap();
        let envelope =
            AccountPairingEnvelopeV1::new(base.clone(), Some(review_context.clone())).unwrap();
        let account = AccountContext::from_pairing_envelope(&envelope).unwrap();
        let request = ContextSigningRequest::new(
            RequestId::new([0x62; 32]),
            NetworkId::Testnet,
            base.account_commitment,
            review_context.review_context_commitment,
            bytes,
        )
        .unwrap();
        validate_context_spend_v2(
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
    fn shared_spend_profiles_cannot_cross_route_at_begin_or_finish() {
        let context = reviewed_context_spend();
        let context_commitment = context.review_context_commitment().unwrap();
        let observed = spend_binding(&context);
        assert!(matches!(
            NativeSpendOperation::begin(context, observed),
            Err(BeginError::BindingMismatch)
        ));

        let legacy = reviewed_spend();
        let observed = spend_binding(&legacy);
        assert!(matches!(
            NativeContextSpendOperation::begin(legacy, observed),
            Err(BeginError::BindingMismatch)
        ));

        let context = reviewed_context_spend();
        let observed = spend_binding(&context);
        let required = context.required_signatures().len();
        let operation = NativeContextSpendOperation::begin(context, observed).unwrap();
        let lease = *operation.lease_bytes();
        let response = operation.finish(&lease, &[0; 32]).unwrap();
        assert_eq!(response.review_context_commitment, context_commitment);
        assert_eq!(response.signatures.len(), required);

        let context = reviewed_context_spend();
        let observed = spend_binding(&context);
        let operation = NativeContextSpendOperation::begin(context, observed).unwrap();
        let mut wrong_lease = *operation.lease_bytes();
        wrong_lease[0] ^= 1;
        assert!(matches!(
            operation.finish(&wrong_lease, &[0; 32]),
            Err(FinishError::LeaseMismatch)
        ));

        let context = reviewed_context_spend();
        let observed = spend_binding(&context);
        let operation = NativeContextSpendOperation::begin(context, observed).unwrap();
        let lease = *operation.lease_bytes();
        assert!(matches!(
            operation.finish(&lease, &[7; 32]),
            Err(FinishError::SigningFailed)
        ));
    }
}
