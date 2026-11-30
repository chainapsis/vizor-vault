//! Closed authority for two to four independent ordinary transactions.
//!
//! Every item remains subject to the ordinary single-recipient policy. The
//! batch adds an ordered, all-or-nothing manifest and cross-item spend checks;
//! it does not grant application admission, linked-transaction, TEX, or
//! broadcast-atomicity semantics.

use std::collections::HashSet;

use orchard::keys::SpendAuthorizingKey;
use pczt::{Pczt, roles::signer::Signer};
use serde::{Deserialize, Serialize};
use sha2::{Digest as _, Sha256};
use thiserror::Error;
use vault_protocol::{
    ActionSignature, BatchDigest, BatchId, IndependentBatchRequest, IndependentBatchResponse,
    IndependentBatchResponseItem, Message, NetworkId, PoolId, SigningRequest, UrFragmentEncoder,
};

use crate::{
    AuthorizationBinding, Error as OrdinaryError, Policy, Review, ReviewNetwork,
    derive_matching_spending_key, signing_account::SigningAccountContext, validate_seed,
    validate_signing_request,
};

const REVIEW_DOMAIN: &[u8] = b"zcash-offline-signer/independent-batch/review/v1";

/// Fixed software authority for the closed independent-transaction profile.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct IndependentBatchPolicy {
    ordinary: Policy,
}

impl IndependentBatchPolicy {
    pub fn bounded_testnet() -> Self {
        Self::bounded(NetworkId::Testnet)
    }

    pub fn bounded(network: NetworkId) -> Self {
        Self::exact(network, crate::SupportedConsensusBranch::Nu6_3)
    }

    pub fn exact(network: NetworkId, consensus_branch: crate::SupportedConsensusBranch) -> Self {
        Self {
            ordinary: Policy {
                network,
                consensus_branch,
                max_pczt_bytes: crate::MAX_PCZT_BYTES,
                max_actions: crate::MAX_ACTIONS,
            },
        }
    }

    fn validate(self) -> Result<Policy, IndependentBatchError> {
        self.ordinary
            .validate_limits()
            .map_err(IndependentBatchError::Policy)?;
        if self.ordinary.max_pczt_bytes != vault_protocol::MAX_PCZT_BYTES
            || vault_protocol::MIN_INDEPENDENT_BATCH_ITEMS != 2
            || vault_protocol::MAX_INDEPENDENT_BATCH_ITEMS != 4
            || vault_protocol::MAX_INDEPENDENT_BATCH_PCZT_BYTES != vault_protocol::MAX_PCZT_BYTES
            || vault_protocol::MAX_ENVELOPE_BYTES != 70 * 1024
        {
            return Err(IndependentBatchError::InvalidProfile);
        }
        Ok(self.ordinary)
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct IndependentBatchItemReview {
    pub index: u32,
    pub request_id: [u8; 32],
    pub request_digest: [u8; 32],
    pub review_hash: [u8; 32],
    pub effect_hash: [u8; 32],
    pub review: Review,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct IndependentBatchReview {
    pub network: ReviewNetwork,
    pub account_commitment: [u8; 32],
    pub batch_id: [u8; 32],
    pub batch_digest: [u8; 32],
    /// Ordered ordinary reviews. Each retains its original expiry height.
    pub items: Vec<IndependentBatchItemReview>,
    pub total_recipient_zat: u64,
    pub total_fee_zat: u64,
    pub total_debit_zat: u64,
}

impl IndependentBatchReview {
    pub fn fee_above_standard(&self) -> bool {
        self.items
            .iter()
            .any(|item| item.review.fee_above_standard())
    }
}

pub struct ValidatedIndependentBatchRequest {
    request: IndependentBatchRequest,
    policy: IndependentBatchPolicy,
    account: SigningAccountContext,
    items: Vec<crate::ValidatedRequest>,
    review: IndependentBatchReview,
    review_hash: [u8; 32],
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct IndependentBatchResponseProjection {
    canonical_bytes: usize,
    fragment_count: usize,
}

impl IndependentBatchResponseProjection {
    pub const fn canonical_bytes(&self) -> usize {
        self.canonical_bytes
    }

    pub const fn fragment_count(&self) -> usize {
        self.fragment_count
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum IndependentBatchProjectionError {
    ResourceLimit,
    Protocol,
}

impl ValidatedIndependentBatchRequest {
    pub fn request(&self) -> &IndependentBatchRequest {
        &self.request
    }

    pub fn batch_digest(&self) -> &BatchDigest {
        &self.request.batch_digest
    }

    pub fn review(&self) -> &IndependentBatchReview {
        &self.review
    }

    pub fn review_hash(&self) -> &[u8; 32] {
        &self.review_hash
    }

    /// Projects the exact protocol-v1 response shape before approval. The
    /// caller applies its product frame ceiling to the returned exact count.
    pub fn response_projection(
        &self,
        fragment_data_bytes: usize,
    ) -> Result<IndependentBatchResponseProjection, IndependentBatchProjectionError> {
        let mut items = Vec::new();
        items
            .try_reserve_exact(self.items.len())
            .map_err(|_| IndependentBatchProjectionError::ResourceLimit)?;
        for (index, validated) in self.items.iter().enumerate() {
            let mut signatures = Vec::new();
            signatures
                .try_reserve_exact(validated.required_signatures.len())
                .map_err(|_| IndependentBatchProjectionError::ResourceLimit)?;
            for location in &validated.required_signatures {
                signatures.push(ActionSignature {
                    pool: location.pool,
                    action_index: location.action_index,
                    signature: [0; 64],
                });
            }
            let response = vault_protocol::SigningResponse::new(
                validated.request_id,
                validated.account_commitment,
                validated.request_digest,
                validated.review_hash,
                signatures,
            )
            .map_err(|_| IndependentBatchProjectionError::Protocol)?;
            items.push(IndependentBatchResponseItem {
                index: u32::try_from(index)
                    .map_err(|_| IndependentBatchProjectionError::ResourceLimit)?,
                effect_hash: self.request.items[index].effect_hash,
                response,
            });
        }
        let response = IndependentBatchResponse::new(&self.request, items)
            .map_err(|_| IndependentBatchProjectionError::Protocol)?;
        let message = Message::IndependentBatchResponse(response);
        let canonical_bytes = message
            .encode()
            .map_err(|_| IndependentBatchProjectionError::Protocol)?
            .len();
        let encoder = UrFragmentEncoder::new(&message, fragment_data_bytes)
            .map_err(|_| IndependentBatchProjectionError::Protocol)?;
        Ok(IndependentBatchResponseProjection {
            canonical_bytes,
            fragment_count: encoder.fragment_count(),
        })
    }

    #[cfg(feature = "native-vault")]
    pub(crate) fn account_commitment(&self) -> vault_protocol::AccountCommitment {
        self.request.account_commitment
    }

    #[cfg(feature = "native-vault")]
    pub(crate) fn authorize_native(self) -> AuthorizedIndependentBatchRequest {
        AuthorizedIndependentBatchRequest { validated: self }
    }

    #[cfg(feature = "test-authorization")]
    pub fn authorize_for_test(self) -> AuthorizedIndependentBatchRequest {
        AuthorizedIndependentBatchRequest { validated: self }
    }
}

/// A distinct one-use token for the complete ordered batch.
pub struct AuthorizedIndependentBatchRequest {
    validated: ValidatedIndependentBatchRequest,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct IndependentBatchAuthorizationBinding {
    batch_id: BatchId,
    batch_digest: BatchDigest,
    review_hash: [u8; 32],
    items: Vec<AuthorizationBinding>,
}

impl From<&ValidatedIndependentBatchRequest> for IndependentBatchAuthorizationBinding {
    fn from(value: &ValidatedIndependentBatchRequest) -> Self {
        Self {
            batch_id: value.request.batch_id,
            batch_digest: value.request.batch_digest,
            review_hash: value.review_hash,
            items: value.items.iter().map(AuthorizationBinding::from).collect(),
        }
    }
}

#[derive(Debug, Error)]
pub enum IndependentBatchError {
    #[error("invalid independent-batch software profile")]
    InvalidProfile,
    #[error("independent-batch policy failed: {0}")]
    Policy(OrdinaryError),
    #[error("independent-batch protocol failed: {0}")]
    Protocol(String),
    #[error("batch item {index} failed ordinary validation: {source}")]
    Ordinary {
        index: usize,
        #[source]
        source: OrdinaryError,
    },
    #[error("batch item {0} does not match its independently derived review")]
    ItemBinding(usize),
    #[error("batch items contain a conflicting spend")]
    ConflictingSpend,
    #[error("independent-batch review encoding failed")]
    ReviewEncoding,
    #[error("authorization does not bind the revalidated independent batch")]
    AuthorizationBindingMismatch,
    #[error("the protected seed does not match the batch account: {0}")]
    Seed(OrdinaryError),
    #[error("batch item {index} signing failed: {source}")]
    Signing {
        index: usize,
        #[source]
        source: OrdinaryError,
    },
}

pub fn validate_independent_batch_request(
    policy: IndependentBatchPolicy,
    request: &IndependentBatchRequest,
    account: &SigningAccountContext,
) -> Result<ValidatedIndependentBatchRequest, IndependentBatchError> {
    let ordinary_policy = policy.validate()?;
    let ordinary_account = account.account_context();
    let export = account.account_export();
    if request.network != ordinary_policy.network
        || ordinary_account.network != ordinary_policy.network
        || export.network != request.network
        || export.account_index != crate::ACCOUNT_INDEX
    {
        return Err(IndependentBatchError::Policy(
            OrdinaryError::NetworkMismatch,
        ));
    }
    if request.account_commitment != ordinary_account.account_commitment
        || export.account_commitment != request.account_commitment
    {
        return Err(IndependentBatchError::Policy(
            OrdinaryError::AccountCommitmentMismatch,
        ));
    }

    // Rebuilding verifies count, order, per-item digests, aggregate byte and
    // money caps, totals, and the complete batch digest before any item review.
    let canonical = IndependentBatchRequest::new(
        request.batch_id,
        request.network,
        request.account_commitment,
        request.items.clone(),
    )
    .map_err(|error| IndependentBatchError::Protocol(error.to_string()))?;
    if &canonical != request {
        return Err(IndependentBatchError::Protocol(
            "non-canonical batch manifest".to_owned(),
        ));
    }

    let mut items = Vec::with_capacity(request.items.len());
    let mut review_items = Vec::with_capacity(request.items.len());
    let mut nullifiers = HashSet::new();
    for (index, item) in request.items.iter().enumerate() {
        let ordinary = SigningRequest::new(
            item.request_id,
            request.network,
            request.account_commitment,
            item.pczt().to_vec(),
        )
        .map_err(|error| IndependentBatchError::Protocol(error.to_string()))?;
        let validated = validate_signing_request(ordinary_policy, &ordinary, ordinary_account)
            .map_err(|source| IndependentBatchError::Ordinary { index, source })?;
        let review = validated.review();
        if item.index != index as u32
            || ordinary.request_digest != item.request_digest
            || validated.review_hash() != &item.review_hash
            || validated.effect_hash() != item.effect_hash.as_bytes()
            || review.external.amount_zat != item.recipient_zat
            || review.fee_zat != item.fee_zat
            || review.external.amount_zat.checked_add(review.fee_zat) != Some(item.total_debit_zat)
        {
            return Err(IndependentBatchError::ItemBinding(index));
        }
        for input in &review.inputs {
            if !nullifiers.insert(input.nullifier) {
                return Err(IndependentBatchError::ConflictingSpend);
            }
        }
        review_items.push(IndependentBatchItemReview {
            index: item.index,
            request_id: *item.request_id.as_bytes(),
            request_digest: *item.request_digest.as_bytes(),
            review_hash: *item.review_hash.as_bytes(),
            effect_hash: *item.effect_hash.as_bytes(),
            review: review.clone(),
        });
        items.push(validated);
    }

    let review = IndependentBatchReview {
        network: request.network.into(),
        account_commitment: *request.account_commitment.as_bytes(),
        batch_id: *request.batch_id.as_bytes(),
        batch_digest: *request.batch_digest.as_bytes(),
        items: review_items,
        total_recipient_zat: request.total_recipient_zat,
        total_fee_zat: request.total_fee_zat,
        total_debit_zat: request.total_debit_zat,
    };
    let review_hash = hash_review(&review)?;
    Ok(ValidatedIndependentBatchRequest {
        request: canonical,
        policy,
        account: account.clone(),
        items,
        review,
        review_hash,
    })
}

pub fn sign_independent_batch_authorized(
    authorized: AuthorizedIndependentBatchRequest,
    seed: &[u8],
) -> Result<IndependentBatchResponse, IndependentBatchError> {
    let validated = authorized.validated;
    let expected = IndependentBatchAuthorizationBinding::from(&validated);
    let fresh = validate_independent_batch_request(
        validated.policy,
        &validated.request,
        &validated.account,
    )?;
    if IndependentBatchAuthorizationBinding::from(&fresh) != expected {
        return Err(IndependentBatchError::AuthorizationBindingMismatch);
    }

    // No seed validation or derivation occurs until the complete manifest and
    // every ordinary item have been revalidated together.
    validate_seed(seed).map_err(IndependentBatchError::Seed)?;
    fresh
        .account
        .transparent_context()
        .verify_selected_seed(fresh.account.account_context(), seed)
        .map_err(|_| IndependentBatchError::Seed(OrdinaryError::SeedDoesNotMatchAccount))?;
    let spending_key = derive_matching_spending_key(fresh.account.account_context(), seed)
        .map_err(IndependentBatchError::Seed)?;
    let ask = SpendAuthorizingKey::from(&spending_key);
    let mut responses = Vec::with_capacity(fresh.items.len());
    for (index, item) in fresh.items.iter().enumerate() {
        let response = sign_validated_item(item, &ask)
            .map_err(|source| IndependentBatchError::Signing { index, source })?;
        responses.push(IndependentBatchResponseItem {
            index: index as u32,
            effect_hash: fresh.request.items[index].effect_hash,
            response,
        });
    }
    IndependentBatchResponse::new(&fresh.request, responses)
        .map_err(|error| IndependentBatchError::Protocol(error.to_string()))
}

fn sign_validated_item(
    validated: &crate::ValidatedRequest,
    ask: &SpendAuthorizingKey,
) -> Result<vault_protocol::SigningResponse, OrdinaryError> {
    let mut pczt = Pczt::parse(&validated.exact_pczt)
        .map_err(|error| OrdinaryError::Parse(format!("{error:?}")))?;
    pczt.resolve_fields()
        .map_err(|error| OrdinaryError::InvalidPczt(format!("field resolution: {error}")))?;
    let mut signer = Signer::new(pczt)
        .map_err(|error| OrdinaryError::InvalidPczt(format!("signer parse: {error:?}")))?;
    for location in &validated.required_signatures {
        signer
            .sign_ironwood(location.action_index as usize, ask)
            .map_err(|error| OrdinaryError::Signing(format!("{error:?}")))?;
    }
    let signed = signer.finish();
    let mut signatures = Vec::with_capacity(validated.required_signatures.len());
    for location in &validated.required_signatures {
        let signature = signed
            .ironwood()
            .actions()
            .get(location.action_index as usize)
            .and_then(|action| *action.spend().spend_auth_sig())
            .ok_or(OrdinaryError::MissingProducedSignature(
                location.action_index,
            ))?;
        signatures.push(ActionSignature {
            pool: PoolId::Ironwood,
            action_index: location.action_index,
            signature,
        });
    }
    vault_protocol::SigningResponse::new(
        validated.request_id,
        validated.account_commitment,
        validated.request_digest,
        validated.review_hash,
        signatures,
    )
    .map_err(|error| OrdinaryError::Protocol(error.to_string()))
}

fn hash_review(review: &IndependentBatchReview) -> Result<[u8; 32], IndependentBatchError> {
    let encoded =
        postcard::to_allocvec(review).map_err(|_| IndependentBatchError::ReviewEncoding)?;
    let mut hasher = Sha256::new();
    hasher.update(REVIEW_DOMAIN);
    hasher.update((encoded.len() as u64).to_be_bytes());
    hasher.update(encoded);
    Ok(hasher.finalize().into())
}

#[cfg(test)]
pub(crate) fn batch_for_current_public_account(
    frozen: &IndependentBatchRequest,
    export: &vault_protocol::AccountExport,
) -> IndependentBatchRequest {
    let account = crate::AccountContext::from_account_export(export).unwrap();
    let items = frozen
        .items
        .iter()
        .map(|item| {
            let request = vault_protocol::SigningRequest::new(
                item.request_id,
                frozen.network,
                export.account_commitment,
                item.pczt().to_vec(),
            )
            .unwrap();
            let validated = crate::validate_signing_request(
                crate::Policy::nu6_3(frozen.network),
                &request,
                &account,
            )
            .unwrap();
            assert_eq!(*validated.effect_hash(), *item.effect_hash.as_bytes());
            assert_eq!(validated.review().external.amount_zat, item.recipient_zat);
            assert_eq!(validated.review().fee_zat, item.fee_zat);
            vault_protocol::IndependentBatchRequestItem::new(
                item.index,
                item.request_id,
                frozen.network,
                export.account_commitment,
                item.pczt().to_vec(),
                *validated.review_hash(),
                item.effect_hash,
                item.recipient_zat,
                item.fee_zat,
                item.total_debit_zat,
            )
            .unwrap()
        })
        .collect();
    IndependentBatchRequest::new(
        frozen.batch_id,
        frozen.network,
        export.account_commitment,
        items,
    )
    .unwrap()
}

#[cfg(test)]
mod tests {
    use super::*;
    use vault_protocol::{
        EffectHash, IndependentBatchRequestItem, Message, RequestDigest, ReviewHash, UrMessageType,
    };

    const SEED: [u8; 32] = [0x53; 32];

    fn account_and_request() -> (SigningAccountContext, IndependentBatchRequest) {
        let Message::AccountExport(account) = Message::decode_for_ur_type(
            UrMessageType::Account.as_str(),
            include_bytes!("../../../fixtures/independent-batch/account-export.cbor"),
        )
        .unwrap() else {
            panic!("account fixture")
        };
        let Message::IndependentBatchRequest(request) = Message::decode_for_ur_type(
            UrMessageType::BatchRequest.as_str(),
            include_bytes!("../../../fixtures/independent-batch/request.cbor"),
        )
        .unwrap() else {
            panic!("batch fixture")
        };
        assert_eq!(request.account_commitment, account.account_commitment);
        let current = crate::account_export_for_public_seed(account.network, &SEED);
        let request = batch_for_current_public_account(&request, &current);
        let context = SigningAccountContext::from_account_export(&current).unwrap();
        (context, request)
    }

    fn validate(
        account: &SigningAccountContext,
        request: &IndependentBatchRequest,
    ) -> Result<ValidatedIndependentBatchRequest, IndependentBatchError> {
        validate_independent_batch_request(
            IndependentBatchPolicy::bounded(request.network),
            request,
            account,
        )
    }

    #[test]
    fn network_bound_legacy_policies_reject_cross_network_requests() {
        let (account, batch) = account_and_request();
        assert!(matches!(
            validate_independent_batch_request(
                IndependentBatchPolicy::bounded(NetworkId::Mainnet),
                &batch,
                &account,
            ),
            Err(IndependentBatchError::Policy(
                OrdinaryError::NetworkMismatch
            ))
        ));
        let Message::SigningRequest(multiple) = Message::decode_for_ur_type(
            UrMessageType::SignRequest.as_str(),
            include_bytes!(
                "../../vault-mobile/test-fixtures/multiple-recipient-native-vault/request.cbor"
            ),
        )
        .unwrap() else {
            panic!("multiple recipient fixture")
        };
        assert!(matches!(
            crate::multiple_recipient::validate_multiple_recipient_signing_request(
                crate::multiple_recipient::MultipleRecipientPolicy::bounded(NetworkId::Mainnet),
                &multiple,
                account.account_context(),
            ),
            Err(OrdinaryError::NetworkMismatch)
        ));
        assert!(IndependentBatchPolicy::bounded_testnet().validate().is_ok());
        assert!(
            IndependentBatchPolicy::bounded(NetworkId::Mainnet)
                .validate()
                .is_ok()
        );
    }

    #[test]
    fn validates_and_signs_the_complete_frozen_batch() {
        let (account, request) = account_and_request();
        let validated = validate(&account, &request).unwrap();
        assert_eq!(validated.review().items.len(), 3);
        assert_eq!(
            validated
                .review()
                .items
                .iter()
                .map(|item| item.review.expiry_height)
                .collect::<Vec<_>>(),
            vec![4_134_060; 3]
        );
        let projection = validated.response_projection(400).unwrap();
        let response = sign_independent_batch_authorized(
            AuthorizedIndependentBatchRequest { validated },
            &SEED,
        )
        .unwrap();
        response.verify_binding(&request).unwrap();
        let message = Message::IndependentBatchResponse(response.clone());
        let actual = message.encode().unwrap();
        let encoder = UrFragmentEncoder::new(&message, 400).unwrap();
        assert_eq!(projection.canonical_bytes(), actual.len());
        assert_eq!(projection.fragment_count(), encoder.fragment_count());
        assert_eq!(response.items.len(), request.items.len());
        assert!(
            response
                .items
                .iter()
                .all(|item| !item.response.signatures.is_empty())
        );
        assert!(
            response.items.iter().all(|item| {
                item.response.signatures.capacity() == item.response.signatures.len()
            })
        );
    }

    #[test]
    fn rejects_manifest_tampering_and_derived_item_substitution() {
        let (account, request) = account_and_request();

        let mut wrong_total = request.clone();
        wrong_total.total_fee_zat += 1;
        assert!(matches!(
            validate(&account, &wrong_total),
            Err(IndependentBatchError::Protocol(_))
        ));

        let mut reordered = request.clone();
        reordered.items.swap(0, 1);
        assert!(matches!(
            validate(&account, &reordered),
            Err(IndependentBatchError::Protocol(_))
        ));

        let mut wrong_digest = request.clone();
        wrong_digest.items[0].request_digest = RequestDigest::new([0x66; 32]);
        assert!(matches!(
            validate(&account, &wrong_digest),
            Err(IndependentBatchError::Protocol(_))
        ));

        let mut items = request.items.clone();
        items[1].effect_hash = EffectHash::new([0x77; 32]);
        let substituted = IndependentBatchRequest::new(
            request.batch_id,
            request.network,
            request.account_commitment,
            items,
        )
        .unwrap();
        assert!(matches!(
            validate(&account, &substituted),
            Err(IndependentBatchError::ItemBinding(1))
        ));

        let mut items = request.items.clone();
        items[0] = IndependentBatchRequestItem::new(
            0,
            items[0].request_id,
            request.network,
            request.account_commitment,
            include_bytes!("../../../fixtures/multiple-recipient/signer-view.pczt").to_vec(),
            ReviewHash::new([0x55; 32]),
            EffectHash::new([0x56; 32]),
            items[0].recipient_zat,
            items[0].fee_zat,
            items[0].total_debit_zat,
        )
        .unwrap();
        let wrong_topology = IndependentBatchRequest::new(
            request.batch_id,
            request.network,
            request.account_commitment,
            items,
        )
        .unwrap();
        assert!(matches!(
            validate(&account, &wrong_topology),
            Err(IndependentBatchError::Ordinary { index: 0, .. })
        ));
    }

    #[test]
    fn rejects_a_sapling_batch_item_with_its_exact_index() {
        let (account, request) = account_and_request();
        let sapling = std::fs::read(
            std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../../fixtures/producer-contract/v5-orchard-to-sapling/signer.pczt"),
        )
        .unwrap();
        let mut items = request.items.clone();
        items[1] = IndependentBatchRequestItem::new(
            1,
            items[1].request_id,
            request.network,
            request.account_commitment,
            sapling,
            items[1].review_hash,
            items[1].effect_hash,
            items[1].recipient_zat,
            items[1].fee_zat,
            items[1].total_debit_zat,
        )
        .unwrap();
        let request = IndependentBatchRequest::new(
            request.batch_id,
            request.network,
            request.account_commitment,
            items,
        )
        .unwrap();
        assert!(matches!(
            validate(&account, &request),
            Err(IndependentBatchError::Ordinary {
                index: 1,
                source: OrdinaryError::UnsupportedSapling,
            })
        ));
    }

    #[test]
    fn rejects_foreign_account_conflicting_spend_and_foreign_seed_before_output() {
        let (account, request) = account_and_request();
        let Message::IndependentBatchRequest(conflicting) = Message::decode_for_ur_type(
            UrMessageType::BatchRequest.as_str(),
            include_bytes!(
                "../../../fixtures/independent-batch/negative/conflicting-input-request.cbor"
            ),
        )
        .unwrap() else {
            panic!("conflicting fixture")
        };
        let conflicting = batch_for_current_public_account(&conflicting, account.account_export());
        assert!(matches!(
            validate(&account, &conflicting),
            Err(IndependentBatchError::ConflictingSpend)
        ));

        let validated = validate(&account, &request).unwrap();
        let result = sign_independent_batch_authorized(
            AuthorizedIndependentBatchRequest { validated },
            &[0x54; 32],
        );
        assert!(matches!(
            result,
            Err(IndependentBatchError::Seed(
                OrdinaryError::SeedDoesNotMatchAccount
            ))
        ));

        let mut substituted_export = account.account_export().clone();
        substituted_export.seed_fingerprint = vault_protocol::SeedFingerprint::new([0x54; 32]);
        let substituted = SigningAccountContext::from_account_export(&substituted_export).unwrap();
        let validated = validate(&substituted, &request).unwrap();
        assert!(matches!(
            sign_independent_batch_authorized(
                AuthorizedIndependentBatchRequest { validated },
                &SEED,
            ),
            Err(IndependentBatchError::Seed(
                OrdinaryError::SeedDoesNotMatchAccount
            ))
        ));
    }
}
