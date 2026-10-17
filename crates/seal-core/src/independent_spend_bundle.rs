//! Native validation for a bounded bundle of independent schema-2 spends.
//!
//! This module does not admit the wire kind, authorize signing, or advertise a
//! capability. It only derives a complete review from already-decoded kind-17
//! protocol values and rejects cross-member dependencies and spend conflicts.

use std::collections::BTreeSet;

use minicbor::Encoder;
use seal_protocol::{
    ReviewHash,
    independent_spend_bundle::{
        IndependentSpendBundleRequest, IndependentSpendBundleRequestItem, IndependentSpendRequest,
        MAX_INDEPENDENT_SPEND_BUNDLE_ITEMS, MIN_INDEPENDENT_SPEND_BUNDLE_ITEMS,
    },
};
use sha2::{Digest as _, Sha256};
use thiserror::Error;

use crate::{
    AccountContext, ReviewNetwork,
    spend_v2::{
        PROVISIONAL_MAX_ACTIONS_PER_POOL, PROVISIONAL_MAX_REQUIRED_SIGNATURES,
        PROVISIONAL_MAX_REVIEW_CBOR_BYTES, PROVISIONAL_MAX_REVIEW_ITEMS,
        PROVISIONAL_MAX_SIGNER_PCZT_BYTES, ReviewPoolV2, SignatureLocationV2, SpendError,
        SpendPolicyV2, SpendReviewV2, SpendScopeV2, ValidatedSpendV2, validate_context_spend_v2,
        validate_spend_v2,
    },
};

const REVIEW_DOMAIN: &[u8] = b"zcash-offline-signer/independent-spend-bundle/review/v1\0";

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct IndependentSpendBundleItemReview {
    pub ordinal: u32,
    pub review_hash: ReviewHash,
    pub review: SpendReviewV2,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct IndependentSpendBundleReview {
    pub network: ReviewNetwork,
    pub account_commitment: [u8; 32],
    pub bundle_id: [u8; 32],
    pub bundle_digest: [u8; 32],
    pub items: Vec<IndependentSpendBundleItemReview>,
    pub total_external_payment_zat: u64,
    pub total_fee_zat: u64,
    pub total_external_debit_zat: u64,
    pub total_actions: u32,
    pub total_required_signatures: u32,
    pub total_review_items: u32,
    pub canonical_review_bytes: u32,
}

pub struct ValidatedIndependentSpendBundle {
    request: IndependentSpendBundleRequest,
    items: Vec<ValidatedSpendV2>,
    review: IndependentSpendBundleReview,
    review_hash: ReviewHash,
}

impl ValidatedIndependentSpendBundle {
    pub fn request(&self) -> &IndependentSpendBundleRequest {
        &self.request
    }

    pub fn review(&self) -> &IndependentSpendBundleReview {
        &self.review
    }

    pub fn review_hash(&self) -> &ReviewHash {
        &self.review_hash
    }

    pub fn member_count(&self) -> usize {
        self.items.len()
    }
}

#[derive(Debug, Error, PartialEq, Eq)]
pub enum IndependentSpendBundleError {
    #[error("independent spend bundle protocol failed: {0}")]
    Protocol(String),
    #[error("the bundle viewing contexts are not coherent")]
    ContextMismatch,
    #[error("bundle member {ordinal} failed schema-2 validation: {source}")]
    Member {
        ordinal: u32,
        #[source]
        source: SpendError,
    },
    #[error("bundle members spend the same shielded input")]
    ConflictingSpend,
    #[error("a bundle member spends another member's shielded output")]
    DependentMember,
    #[error("bundle exceeds the aggregate PCZT byte budget")]
    ResourceBytes,
    #[error("bundle exceeds the aggregate per-pool action budget")]
    ResourcePoolActions,
    #[error("bundle exceeds the aggregate action budget")]
    ResourceActions,
    #[error("bundle exceeds the aggregate signature budget")]
    ResourceSignatures,
    #[error("bundle exceeds the aggregate review-item budget")]
    ResourceReviewItems,
    #[error("canonical bundle review exceeds the byte budget")]
    ResourceReviewBytes,
    #[error("bundle total overflow")]
    Overflow,
    #[error("canonical bundle review could not be encoded")]
    ReviewEncoding,
}

pub fn validate_independent_spend_bundle(
    request: &IndependentSpendBundleRequest,
    legacy_account: &AccountContext,
    paired_account: &AccountContext,
) -> Result<ValidatedIndependentSpendBundle, IndependentSpendBundleError> {
    let canonical = IndependentSpendBundleRequest::decode(
        &request
            .encode()
            .map_err(|error| IndependentSpendBundleError::Protocol(error.to_string()))?,
    )
    .map_err(|error| IndependentSpendBundleError::Protocol(error.to_string()))?;
    if &canonical != request
        || !(MIN_INDEPENDENT_SPEND_BUNDLE_ITEMS..=MAX_INDEPENDENT_SPEND_BUNDLE_ITEMS)
            .contains(&request.items.len())
    {
        return Err(IndependentSpendBundleError::Protocol(
            "non-canonical bundle request".to_owned(),
        ));
    }
    ensure_contexts(request, legacy_account, paired_account)?;

    let policy = SpendPolicyV2::provisional(request.network);
    let mut validated_items = Vec::with_capacity(request.items.len());
    for item in &request.items {
        let validated = validate_item(policy, item, legacy_account, paired_account)?;
        if !matches!(validated.review().scope, SpendScopeV2::Single) {
            return Err(IndependentSpendBundleError::Member {
                ordinal: item.ordinal,
                source: SpendError::DependentNotEnabled,
            });
        }
        validated_items.push(validated);
    }

    validate_aggregate_resources(&validated_items)?;
    validate_independence(&validated_items)?;
    let mut review = build_review(request, &validated_items)?;
    let encoded = stabilize_bundle_review(
        request,
        &validated_items,
        &mut review,
        PROVISIONAL_MAX_REVIEW_CBOR_BYTES,
    )?;
    if encoded.len() > PROVISIONAL_MAX_REVIEW_CBOR_BYTES {
        return Err(IndependentSpendBundleError::ResourceReviewBytes);
    }
    let review_hash = ReviewHash::new(
        Sha256::new()
            .chain_update(REVIEW_DOMAIN)
            .chain_update(&encoded)
            .finalize()
            .into(),
    );

    Ok(ValidatedIndependentSpendBundle {
        request: canonical,
        items: validated_items,
        review,
        review_hash,
    })
}

fn stabilize_bundle_review(
    request: &IndependentSpendBundleRequest,
    items: &[ValidatedSpendV2],
    review: &mut IndependentSpendBundleReview,
    max_bytes: usize,
) -> Result<Vec<u8>, IndependentSpendBundleError> {
    for _ in 0..4 {
        let encoded = encode_bundle_review(request, items, review)?;
        if encoded.len() > max_bytes {
            return Err(IndependentSpendBundleError::ResourceReviewBytes);
        }
        let length = encoded
            .len()
            .try_into()
            .map_err(|_| IndependentSpendBundleError::ResourceReviewBytes)?;
        if review.canonical_review_bytes == length {
            return Ok(encoded);
        }
        review.canonical_review_bytes = length;
    }
    Err(IndependentSpendBundleError::ReviewEncoding)
}

fn ensure_contexts(
    request: &IndependentSpendBundleRequest,
    legacy: &AccountContext,
    paired: &AccountContext,
) -> Result<(), IndependentSpendBundleError> {
    if legacy.network() != request.network
        || paired.network() != request.network
        || legacy.account_commitment() != request.account_commitment
        || paired.account_commitment() != request.account_commitment
        || legacy.review_context_commitment().is_some()
        || paired.review_context_commitment().is_none()
    {
        return Err(IndependentSpendBundleError::ContextMismatch);
    }
    Ok(())
}

fn validate_item(
    policy: SpendPolicyV2,
    item: &IndependentSpendBundleRequestItem,
    legacy: &AccountContext,
    paired: &AccountContext,
) -> Result<ValidatedSpendV2, IndependentSpendBundleError> {
    match &item.request {
        IndependentSpendRequest::Signing(request) => {
            validate_spend_v2(policy, request, legacy, SpendScopeV2::Single)
        }
        IndependentSpendRequest::Context(request) => {
            validate_context_spend_v2(policy, request, paired, SpendScopeV2::Single)
        }
    }
    .map_err(|source| IndependentSpendBundleError::Member {
        ordinal: item.ordinal,
        source,
    })
}

fn validate_aggregate_resources(
    items: &[ValidatedSpendV2],
) -> Result<(), IndependentSpendBundleError> {
    let mut pczt_bytes = 0usize;
    let mut actions = 0usize;
    let mut pool_actions = [0usize; 4];
    let mut signatures = 0usize;
    let mut review_items = 0usize;
    for item in items {
        let review = item.review();
        pczt_bytes = pczt_bytes
            .checked_add(review.resource_usage.signer_pczt_bytes as usize)
            .ok_or(IndependentSpendBundleError::Overflow)?;
        actions = actions
            .checked_add(review.resource_usage.total_actions as usize)
            .ok_or(IndependentSpendBundleError::Overflow)?;
        signatures = signatures
            .checked_add(review.resource_usage.required_signatures as usize)
            .ok_or(IndependentSpendBundleError::Overflow)?;
        review_items = review_items
            .checked_add(item.dependency_metadata().review_items)
            .ok_or(IndependentSpendBundleError::Overflow)?;
        for count in &review.action_counts {
            let index = pool_index(count.pool);
            pool_actions[index] = pool_actions[index]
                .checked_add(count.actions as usize)
                .ok_or(IndependentSpendBundleError::Overflow)?;
        }
    }
    if pczt_bytes > PROVISIONAL_MAX_SIGNER_PCZT_BYTES {
        return Err(IndependentSpendBundleError::ResourceBytes);
    }
    if pool_actions
        .into_iter()
        .any(|count| count > PROVISIONAL_MAX_ACTIONS_PER_POOL)
    {
        return Err(IndependentSpendBundleError::ResourcePoolActions);
    }
    if actions > crate::spend_v2::PROVISIONAL_MAX_TOTAL_ACTIONS {
        return Err(IndependentSpendBundleError::ResourceActions);
    }
    if signatures > PROVISIONAL_MAX_REQUIRED_SIGNATURES {
        return Err(IndependentSpendBundleError::ResourceSignatures);
    }
    if review_items > PROVISIONAL_MAX_REVIEW_ITEMS {
        return Err(IndependentSpendBundleError::ResourceReviewItems);
    }
    Ok(())
}

fn validate_independence(items: &[ValidatedSpendV2]) -> Result<(), IndependentSpendBundleError> {
    let mut spends = BTreeSet::new();
    for item in items {
        for input in &item.dependency_metadata().required_inputs {
            if !spends.insert((pool_index(input.pool), input.nullifier)) {
                return Err(IndependentSpendBundleError::ConflictingSpend);
            }
        }
    }
    for (input_member, item) in items.iter().enumerate() {
        for input in &item.dependency_metadata().required_inputs {
            if items.iter().enumerate().any(|(output_member, candidate)| {
                output_member != input_member
                    && candidate
                        .dependency_metadata()
                        .verified_outputs
                        .iter()
                        .any(|output| {
                            output.pool == input.pool
                                && output.note_commitment == input.note_commitment
                        })
            }) {
                return Err(IndependentSpendBundleError::DependentMember);
            }
        }
    }
    Ok(())
}

fn build_review(
    request: &IndependentSpendBundleRequest,
    items: &[ValidatedSpendV2],
) -> Result<IndependentSpendBundleReview, IndependentSpendBundleError> {
    let mut item_reviews = Vec::with_capacity(items.len());
    let mut external_payment = 0u64;
    let mut fees = 0u64;
    let mut external_debit = 0u64;
    let mut actions = 0u32;
    let mut signatures = 0u32;
    let mut review_items = 0u32;
    for (manifest, item) in request.items.iter().zip(items) {
        let review = item.review();
        external_payment = external_payment
            .checked_add(review.external_payment_zat)
            .ok_or(IndependentSpendBundleError::Overflow)?;
        fees = fees
            .checked_add(review.fee_zat)
            .ok_or(IndependentSpendBundleError::Overflow)?;
        external_debit = external_debit
            .checked_add(review.external_debit_zat)
            .ok_or(IndependentSpendBundleError::Overflow)?;
        actions = actions
            .checked_add(review.resource_usage.total_actions)
            .ok_or(IndependentSpendBundleError::Overflow)?;
        signatures = signatures
            .checked_add(review.resource_usage.required_signatures)
            .ok_or(IndependentSpendBundleError::Overflow)?;
        review_items = review_items
            .checked_add(
                item.dependency_metadata()
                    .review_items
                    .try_into()
                    .map_err(|_| IndependentSpendBundleError::Overflow)?,
            )
            .ok_or(IndependentSpendBundleError::Overflow)?;
        item_reviews.push(IndependentSpendBundleItemReview {
            ordinal: manifest.ordinal,
            review_hash: *item.review_hash(),
            review: review.clone(),
        });
    }
    Ok(IndependentSpendBundleReview {
        network: request.network.into(),
        account_commitment: *request.account_commitment.as_bytes(),
        bundle_id: request.bundle_id.0,
        bundle_digest: request.bundle_digest.0,
        items: item_reviews,
        total_external_payment_zat: external_payment,
        total_fee_zat: fees,
        total_external_debit_zat: external_debit,
        total_actions: actions,
        total_required_signatures: signatures,
        total_review_items: review_items,
        canonical_review_bytes: 0,
    })
}

fn encode_bundle_review(
    request: &IndependentSpendBundleRequest,
    items: &[ValidatedSpendV2],
    review: &IndependentSpendBundleReview,
) -> Result<Vec<u8>, IndependentSpendBundleError> {
    let mut encoder = Encoder::new(Vec::new());
    encoder
        .array(8)
        .and_then(|value| value.u8(1))
        .and_then(|value| value.bytes(&review.bundle_id))
        .and_then(|value| value.bytes(&review.bundle_digest))
        .and_then(|value| value.u8(request.network as u8))
        .and_then(|value| value.bytes(&review.account_commitment))
        .and_then(|value| value.array(items.len() as u64))
        .map_err(|_| IndependentSpendBundleError::ReviewEncoding)?;
    for (manifest, item) in request.items.iter().zip(items) {
        let context = item.review_context_commitment();
        let member_review = item.canonical_review_bytes().map_err(|source| {
            IndependentSpendBundleError::Member {
                ordinal: manifest.ordinal,
                source,
            }
        })?;
        encoder
            .array(9)
            .and_then(|value| value.u32(manifest.ordinal))
            .and_then(|value| value.bytes(item.request_digest().as_bytes()))
            .map_err(|_| IndependentSpendBundleError::ReviewEncoding)?;
        match context {
            Some(context) => encoder
                .bytes(context.as_bytes())
                .map_err(|_| IndependentSpendBundleError::ReviewEncoding)?,
            None => encoder
                .null()
                .map_err(|_| IndependentSpendBundleError::ReviewEncoding)?,
        };
        encoder
            .bytes(item.review_hash().as_bytes())
            .and_then(|value| value.bytes(item.effect_hash()))
            .and_then(|value| value.bytes(item.shielded_sighash()))
            .and_then(|value| value.array(item.required_signatures().len() as u64))
            .map_err(|_| IndependentSpendBundleError::ReviewEncoding)?;
        for location in item.required_signatures() {
            encode_location(&mut encoder, manifest.ordinal, location)?;
        }
        encoder
            .bytes(&member_review)
            .and_then(|value| value.u32(item.review().resource_usage.review_cbor_bytes))
            .map_err(|_| IndependentSpendBundleError::ReviewEncoding)?;
    }
    encoder
        .array(6)
        .and_then(|value| value.u64(review.total_external_payment_zat))
        .and_then(|value| value.u64(review.total_fee_zat))
        .and_then(|value| value.u64(review.total_external_debit_zat))
        .and_then(|value| value.u32(review.total_actions))
        .and_then(|value| value.u32(review.total_required_signatures))
        .and_then(|value| value.u32(review.total_review_items))
        .and_then(|value| value.u32(review.canonical_review_bytes))
        .map_err(|_| IndependentSpendBundleError::ReviewEncoding)?;
    Ok(encoder.into_writer())
}

fn encode_location(
    encoder: &mut Encoder<Vec<u8>>,
    ordinal: u32,
    location: &SignatureLocationV2,
) -> Result<(), IndependentSpendBundleError> {
    encoder
        .array(3)
        .and_then(|value| value.u32(ordinal))
        .and_then(|value| value.u8(pool_index(location.pool) as u8))
        .and_then(|value| value.u32(location.action_index))
        .map_err(|_| IndependentSpendBundleError::ReviewEncoding)?;
    Ok(())
}

const fn pool_index(pool: ReviewPoolV2) -> usize {
    match pool {
        ReviewPoolV2::Transparent => 0,
        ReviewPoolV2::Sapling => 1,
        ReviewPoolV2::Orchard => 2,
        ReviewPoolV2::Ironwood => 3,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use seal_protocol::{
        AccountCapabilities, AccountExport, AccountPairingEnvelopeV1, ContextSigningRequest,
        NetworkId, RequestId, ReviewContextCapabilities, SaplingReviewContextV1, SeedFingerprint,
        SigningRequest,
    };
    use zcash_address::unified::{Encoding, Fvk, Ufvk};
    use zcash_keys::keys::UnifiedSpendingKey;
    use zcash_protocol::consensus::{Network, Parameters as _};
    use zip32::AccountId;

    const SEED: [u8; 32] = [0; 32];

    fn contexts() -> (AccountContext, AccountContext) {
        let network = Network::TestNetwork;
        let usk = UnifiedSpendingKey::from_seed(&network, &SEED, AccountId::ZERO).unwrap();
        let full = usk.to_unified_full_viewing_key();
        let orchard = full.orchard().unwrap();
        let canonical = Ufvk::try_from_items(vec![Fvk::Orchard(orchard.to_bytes())])
            .unwrap()
            .encode(&network.network_type());
        let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(&SEED).unwrap();
        let base = AccountExport::new(
            NetworkId::Testnet,
            0,
            SeedFingerprint::new(fingerprint.to_bytes()),
            canonical,
            AccountCapabilities::new(AccountCapabilities::KNOWN_MASK).unwrap(),
        )
        .unwrap();
        let context = SaplingReviewContextV1::new(
            base.account_commitment,
            full.sapling().unwrap().to_bytes(),
            ReviewContextCapabilities::new(ReviewContextCapabilities::VERIFY_SAPLING_OUTPUTS_V1)
                .unwrap(),
        )
        .unwrap();
        let legacy = AccountContext::from_pairing_envelope(
            &AccountPairingEnvelopeV1::new(base.clone(), None).unwrap(),
        )
        .unwrap();
        let paired = AccountContext::from_pairing_envelope(
            &AccountPairingEnvelopeV1::new(base, Some(context)).unwrap(),
        )
        .unwrap();
        (legacy, paired)
    }

    fn pczt(name: &str) -> Vec<u8> {
        std::fs::read(
            std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../../fixtures/producer-contract")
                .join(name)
                .join("signer.pczt"),
        )
        .unwrap()
    }

    fn bundle(names: &[&str], context_at: Option<usize>) -> IndependentSpendBundleRequest {
        let (legacy, paired) = contexts();
        let items = names
            .iter()
            .enumerate()
            .map(|(index, name)| {
                let id = RequestId::new([index as u8 + 1; 32]);
                let request = if context_at == Some(index) {
                    IndependentSpendRequest::Context(
                        ContextSigningRequest::new(
                            id,
                            NetworkId::Testnet,
                            paired.account_commitment(),
                            paired.review_context_commitment().unwrap(),
                            pczt(name),
                        )
                        .unwrap(),
                    )
                } else {
                    IndependentSpendRequest::Signing(
                        SigningRequest::new(
                            id,
                            NetworkId::Testnet,
                            legacy.account_commitment(),
                            pczt(name),
                        )
                        .unwrap(),
                    )
                };
                IndependentSpendBundleRequestItem {
                    ordinal: index as u32,
                    request,
                }
            })
            .collect();
        IndependentSpendBundleRequest::new(
            seal_protocol::independent_spend_bundle::IndependentSpendBundleId([0x44; 32]),
            NetworkId::Testnet,
            legacy.account_commitment(),
            items,
        )
        .unwrap()
    }

    #[test]
    fn validates_external_self_and_migration_totals_with_mixed_child_kinds() {
        let (legacy, paired) = contexts();
        let external = validate_independent_spend_bundle(
            &bundle(
                &[
                    "ordinary-positive-change",
                    "scheduled-child-consolidation-0",
                ],
                Some(1),
            ),
            &legacy,
            &paired,
        )
        .unwrap();
        assert_eq!(external.member_count(), 2);
        assert!(external.review().total_external_debit_zat > external.review().total_fee_zat);
        let full_review =
            encode_bundle_review(external.request(), &external.items, external.review()).unwrap();
        assert_eq!(
            external.review().canonical_review_bytes as usize,
            full_review.len()
        );
        let member_review_bytes = external
            .items
            .iter()
            .map(|item| item.canonical_review_bytes().unwrap().len())
            .sum::<usize>();
        assert!(full_review.len() > member_review_bytes);
        let mut bounded_review = external.review().clone();
        bounded_review.canonical_review_bytes = 0;
        assert_eq!(
            stabilize_bundle_review(
                external.request(),
                &external.items,
                &mut bounded_review,
                full_review.len() - 1,
            ),
            Err(IndependentSpendBundleError::ResourceReviewBytes)
        );
        assert!(
            external.items[0]
                .dependency_metadata()
                .required_inputs
                .len()
                < external.items[0].review().inputs.len(),
            "preauthorized dummy padding must not enter conflict authority"
        );

        let owned = validate_independent_spend_bundle(
            &bundle(
                &["ordinary-self-payment", "scheduled-child-consolidation-0"],
                None,
            ),
            &legacy,
            &paired,
        )
        .unwrap();
        assert!(owned.review().total_external_payment_zat > 0);
        assert_eq!(
            owned.review().total_external_debit_zat,
            owned.review().total_fee_zat
        );
    }

    #[test]
    fn rejects_cross_member_double_spend() {
        let (legacy, paired) = contexts();
        let request = bundle(
            &["ordinary-positive-change", "ordinary-positive-change"],
            None,
        );
        assert!(matches!(
            validate_independent_spend_bundle(&request, &legacy, &paired),
            Err(IndependentSpendBundleError::ConflictingSpend)
        ));
    }

    #[test]
    fn rejects_real_parent_child_commitment_dependency() {
        let (legacy, paired) = contexts();
        let request = bundle(
            &[
                "preparation-consolidation-1",
                "scheduled-child-consolidation-0",
            ],
            None,
        );
        assert!(matches!(
            validate_independent_spend_bundle(&request, &legacy, &paired),
            Err(IndependentSpendBundleError::DependentMember)
        ));
    }

    #[test]
    fn zero_value_required_inputs_remain_in_private_dependency_metadata() {
        let (legacy, paired) = contexts();
        let request = bundle(
            &["preparation-consolidation-0", "ordinary-self-payment"],
            None,
        );
        let validated = validate_independent_spend_bundle(&request, &legacy, &paired).unwrap();
        let first = &validated.items[0];
        let zero_required = first
            .review()
            .inputs
            .iter()
            .filter(|input| {
                input.value_zat == 0
                    && input.authorization == crate::spend_v2::InputAuthorizationV2::Required
            })
            .count();
        assert!(zero_required > 0);
        assert_eq!(
            first.dependency_metadata().required_inputs.len(),
            first.required_signatures().len()
        );
        assert!(
            first
                .dependency_metadata()
                .required_inputs
                .iter()
                .all(|input| input.note_commitment != [0; 32])
        );

        let zero_output_bundle = bundle(
            &["ordinary-zero-change", "scheduled-child-consolidation-0"],
            None,
        );
        let zero_output =
            validate_independent_spend_bundle(&zero_output_bundle, &legacy, &paired).unwrap();
        let ordinary = &zero_output.items[0];
        let shielded_actions = ordinary
            .review()
            .action_counts
            .iter()
            .filter(|count| matches!(count.pool, ReviewPoolV2::Orchard | ReviewPoolV2::Ironwood))
            .map(|count| count.actions as usize)
            .sum::<usize>();
        assert_eq!(
            ordinary.dependency_metadata().verified_outputs.len(),
            shielded_actions,
            "zero-value action outputs remain dependency candidates"
        );
        assert!(ordinary.review().outputs.len() < shielded_actions);
    }
}
