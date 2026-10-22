//! Native validation for a bounded bundle of independent schema-2 spends.
//!
//! Derives a complete review from already-decoded kind-17 protocol values and
//! rejects cross-member dependencies and spend conflicts. Native authorization
//! revalidates every member before signing. Wire admission and capability
//! advertisement remain outside this module.

use std::collections::BTreeSet;

use minicbor::Encoder;
use sha2::{Digest as _, Sha256};
use thiserror::Error;
#[cfg(feature = "native-vault")]
use vault_protocol::{
    MAX_ACTION_SIGNATURES, MAX_ENVELOPE_BYTES, PoolId, SigningResponse,
    independent_spend_bundle::{
        IndependentSpendBundleResponse, IndependentSpendBundleResponseItem,
        IndependentSpendResponse,
    },
};
use vault_protocol::{
    ReviewHash,
    independent_spend_bundle::{
        IndependentSpendBundleRequest, IndependentSpendBundleRequestItem, IndependentSpendRequest,
        MAX_INDEPENDENT_SPEND_BUNDLE_ITEMS, MIN_INDEPENDENT_SPEND_BUNDLE_ITEMS,
    },
};
#[cfg(feature = "native-vault")]
use zeroize::Zeroize;

#[cfg(all(test, feature = "native-vault"))]
use crate::spend_v2::{revalidate_bundle_member, sign_revalidated_bundle_member};
use crate::{
    AccountContext, ReviewNetwork,
    spend_v2::{
        PROVISIONAL_MAX_ACTIONS_PER_POOL, PROVISIONAL_MAX_REQUIRED_SIGNATURES,
        PROVISIONAL_MAX_REVIEW_CBOR_BYTES, PROVISIONAL_MAX_REVIEW_ITEMS,
        PROVISIONAL_MAX_SIGNER_PCZT_BYTES, ReviewPoolV2, SignatureLocationV2, SpendError,
        SpendPolicyV2, SpendReviewV2, SpendScopeV2, ValidatedSpendV2, validate_spend_v2,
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
    #[error("bundle member {ordinal} failed terminal signing: {source}")]
    Signing {
        ordinal: u32,
        #[source]
        source: SpendError,
    },
}

/// Revalidates every original child and its complete immutable binding before
/// signing the first member. The returned kind-18 response is all-or-nothing.
#[cfg(all(test, feature = "native-vault"))]
pub(crate) fn sign_independent_spend_bundle_authorized(
    validated: ValidatedIndependentSpendBundle,
    seed: &[u8],
) -> Result<IndependentSpendBundleResponse, IndependentSpendBundleError> {
    sign_independent_spend_bundle_with_observer(validated, seed, |_| {})
}

#[cfg(feature = "native-vault")]
pub(crate) fn sign_independent_spend_bundle_with_context(
    validated: ValidatedIndependentSpendBundle,
    mut context: crate::native_vault::FreshVaultSigningContext,
) -> Result<IndependentSpendBundleResponse, IndependentSpendBundleError> {
    let ValidatedIndependentSpendBundle {
        request,
        items,
        review,
        review_hash: _,
    } = validated;
    let mut revalidated = Vec::with_capacity(items.len());
    for (manifest, item) in request.items.iter().zip(items) {
        let member = crate::spend_v2::revalidate_bundle_member_with_context(item, &context)
            .map_err(|source| IndependentSpendBundleError::Signing {
                ordinal: manifest.ordinal,
                source,
            })?;
        revalidated.push((manifest.ordinal, member));
    }
    let mut transparent_children = std::collections::BTreeSet::new();
    for (_, member) in &revalidated {
        member.collect_transparent_children(&mut transparent_children);
    }
    let signing_keys = context
        .prepare_signing_keys(transparent_children)
        .map_err(|_| IndependentSpendBundleError::Signing {
            ordinal: request.items.first().map_or(0, |item| item.ordinal),
            source: SpendError::SeedMismatch,
        })?;

    let mut response = ZeroizingBundleResponse::new(IndependentSpendBundleResponse {
        bundle_id: request.bundle_id,
        network: request.network,
        account_commitment: request.account_commitment,
        bundle_digest: request.bundle_digest,
        items: Vec::with_capacity(revalidated.len()),
    });
    for ((manifest, expected_review), (ordinal, member)) in
        request.items.iter().zip(&review.items).zip(revalidated)
    {
        debug_assert_eq!(manifest.ordinal, ordinal);
        let mut signed =
            crate::spend_v2::sign_revalidated_bundle_member_with_keys(member, &signing_keys)
                .map_err(|source| IndependentSpendBundleError::Signing { ordinal, source })?;
        if signed.review_hash != expected_review.review_hash {
            zeroize_signatures(&mut signed.signatures);
            return Err(IndependentSpendBundleError::Signing {
                ordinal,
                source: SpendError::ReviewBinding,
            });
        }
        let expected_locations = match signature_locations(&signed.required) {
            Ok(locations) => locations,
            Err(source) => {
                zeroize_signatures(&mut signed.signatures);
                return Err(IndependentSpendBundleError::Signing { ordinal, source });
            }
        };
        let mut signatures = signed.signatures;
        signatures.sort_unstable_by_key(|signature| (signature.pool as u8, signature.action_index));
        if let Err(source) = verify_locations(&signatures, &expected_locations) {
            zeroize_signatures(&mut signatures);
            return Err(IndependentSpendBundleError::Signing { ordinal, source });
        }
        let child_response = IndependentSpendResponse::Signing(SigningResponse {
            request_id: signed.request_id,
            account_commitment: signed.account_commitment,
            request_digest: signed.request_digest,
            review_hash: signed.review_hash,
            signatures,
        });
        response
            .get_mut()
            .items
            .push(IndependentSpendBundleResponseItem {
                ordinal,
                response: child_response,
            });
    }
    validate_response_for_publication(&request, response.get())?;
    for ((expected, signed), manifest) in review
        .items
        .iter()
        .zip(&response.get().items)
        .zip(&request.items)
    {
        if expected.ordinal != signed.ordinal || expected.ordinal != manifest.ordinal {
            return Err(IndependentSpendBundleError::Protocol(
                "response ordinal binding".to_owned(),
            ));
        }
        let IndependentSpendResponse::Signing(value) = &signed.response;
        if value.review_hash != expected.review_hash {
            return Err(IndependentSpendBundleError::Protocol(
                "response review binding".to_owned(),
            ));
        }
    }
    Ok(response.into_inner())
}

#[cfg(all(test, feature = "native-vault"))]
fn sign_independent_spend_bundle_with_observer(
    validated: ValidatedIndependentSpendBundle,
    seed: &[u8],
    mut before_sign: impl FnMut(u32),
) -> Result<IndependentSpendBundleResponse, IndependentSpendBundleError> {
    let ValidatedIndependentSpendBundle {
        request,
        items,
        review,
        review_hash: _,
    } = validated;

    let mut revalidated = Vec::with_capacity(items.len());
    for (manifest, item) in request.items.iter().zip(items) {
        let member = revalidate_bundle_member(item, seed).map_err(|source| {
            IndependentSpendBundleError::Signing {
                ordinal: manifest.ordinal,
                source,
            }
        })?;
        revalidated.push((manifest.ordinal, member));
    }

    let mut response = ZeroizingBundleResponse::new(IndependentSpendBundleResponse {
        bundle_id: request.bundle_id,
        network: request.network,
        account_commitment: request.account_commitment,
        bundle_digest: request.bundle_digest,
        items: Vec::with_capacity(revalidated.len()),
    });
    for ((manifest, expected_review), (ordinal, member)) in
        request.items.iter().zip(&review.items).zip(revalidated)
    {
        debug_assert_eq!(manifest.ordinal, ordinal);
        before_sign(ordinal);
        let mut signed = sign_revalidated_bundle_member(member, seed)
            .map_err(|source| IndependentSpendBundleError::Signing { ordinal, source })?;
        if signed.review_hash != expected_review.review_hash {
            zeroize_signatures(&mut signed.signatures);
            return Err(IndependentSpendBundleError::Signing {
                ordinal,
                source: SpendError::ReviewBinding,
            });
        }
        let expected_locations = match signature_locations(&signed.required) {
            Ok(locations) => locations,
            Err(source) => {
                zeroize_signatures(&mut signed.signatures);
                return Err(IndependentSpendBundleError::Signing { ordinal, source });
            }
        };
        let mut signatures = signed.signatures;
        signatures.sort_unstable_by_key(|signature| (signature.pool as u8, signature.action_index));
        if let Err(source) = verify_locations(&signatures, &expected_locations) {
            zeroize_signatures(&mut signatures);
            return Err(IndependentSpendBundleError::Signing { ordinal, source });
        }
        let child_response = IndependentSpendResponse::Signing(SigningResponse {
            request_id: signed.request_id,
            account_commitment: signed.account_commitment,
            request_digest: signed.request_digest,
            review_hash: signed.review_hash,
            signatures,
        });
        response
            .get_mut()
            .items
            .push(IndependentSpendBundleResponseItem {
                ordinal,
                response: child_response,
            });
    }

    validate_response_for_publication(&request, response.get())?;
    for ((expected, signed), manifest) in review
        .items
        .iter()
        .zip(&response.get().items)
        .zip(&request.items)
    {
        if expected.ordinal != signed.ordinal || expected.ordinal != manifest.ordinal {
            return Err(IndependentSpendBundleError::Protocol(
                "response ordinal binding".to_owned(),
            ));
        }
        let IndependentSpendResponse::Signing(value) = &signed.response;
        let actual_review_hash = value.review_hash;
        if actual_review_hash != expected.review_hash {
            return Err(IndependentSpendBundleError::Protocol(
                "response review binding".to_owned(),
            ));
        }
    }
    Ok(response.into_inner())
}

#[cfg(feature = "native-vault")]
fn validate_response_for_publication(
    request: &IndependentSpendBundleRequest,
    response: &IndependentSpendBundleResponse,
) -> Result<(), IndependentSpendBundleError> {
    response
        .verify_binding(request)
        .map_err(|error| IndependentSpendBundleError::Protocol(error.to_string()))?;
    let encoded_len = canonical_response_len(response)?;
    if encoded_len > MAX_ENVELOPE_BYTES {
        return Err(IndependentSpendBundleError::Protocol(format!(
            "response envelope too large: {encoded_len}"
        )));
    }
    Ok(())
}

#[cfg(feature = "native-vault")]
fn canonical_response_len(
    response: &IndependentSpendBundleResponse,
) -> Result<usize, IndependentSpendBundleError> {
    if !(MIN_INDEPENDENT_SPEND_BUNDLE_ITEMS..=MAX_INDEPENDENT_SPEND_BUNDLE_ITEMS)
        .contains(&response.items.len())
    {
        return Err(IndependentSpendBundleError::Protocol(
            "response item count".to_owned(),
        ));
    }
    let bytes32 = cbor_bytes_len(32)?;
    let bytes64 = cbor_bytes_len(64)?;
    let mut signature_count = 0usize;
    let mut len = cbor_array_len(7)
        .checked_add(cbor_uint_len(vault_protocol::PROTOCOL_VERSION as u64))
        .and_then(|value| {
            value.checked_add(cbor_uint_len(
                vault_protocol::independent_spend_bundle::INDEPENDENT_SPEND_BUNDLE_RESPONSE_KIND
                    as u64,
            ))
        })
        .and_then(|value| value.checked_add(bytes32))
        .and_then(|value| value.checked_add(cbor_uint_len(response.network as u64)))
        .and_then(|value| value.checked_add(bytes32))
        .and_then(|value| value.checked_add(bytes32))
        .and_then(|value| value.checked_add(cbor_array_len(response.items.len())))
        .ok_or(IndependentSpendBundleError::Overflow)?;

    for (expected_ordinal, item) in response.items.iter().enumerate() {
        if item.ordinal != expected_ordinal as u32 {
            return Err(IndependentSpendBundleError::Protocol(
                "response item order".to_owned(),
            ));
        }
        let IndependentSpendResponse::Signing(value) = &item.response;
        let field_count = 7usize;
        let signatures = value.signatures.as_slice();
        if signatures.is_empty() || signatures.len() > MAX_ACTION_SIGNATURES {
            return Err(IndependentSpendBundleError::Protocol(
                "response signature count".to_owned(),
            ));
        }
        signature_count = signature_count
            .checked_add(signatures.len())
            .ok_or(IndependentSpendBundleError::Overflow)?;
        if signature_count > MAX_ACTION_SIGNATURES {
            return Err(IndependentSpendBundleError::ResourceSignatures);
        }
        for pair in signatures.windows(2) {
            if (pair[0].pool as u8, pair[0].action_index)
                >= (pair[1].pool as u8, pair[1].action_index)
            {
                return Err(IndependentSpendBundleError::Protocol(
                    "response signature order".to_owned(),
                ));
            }
        }

        let fixed_fields = 4usize;
        let fixed_bytes = bytes32
            .checked_mul(fixed_fields)
            .ok_or(IndependentSpendBundleError::Overflow)?;
        let mut child_len = cbor_array_len(field_count)
            .checked_add(cbor_uint_len(vault_protocol::PROTOCOL_VERSION as u64))
            .and_then(|value| value.checked_add(cbor_uint_len(3)))
            .and_then(|value| value.checked_add(fixed_bytes))
            .and_then(|value| value.checked_add(cbor_array_len(signatures.len())))
            .ok_or(IndependentSpendBundleError::Overflow)?;
        for signature in signatures {
            child_len = child_len
                .checked_add(cbor_array_len(3))
                .and_then(|value| value.checked_add(cbor_uint_len(signature.pool as u64)))
                .and_then(|value| value.checked_add(cbor_uint_len(signature.action_index as u64)))
                .and_then(|value| value.checked_add(bytes64))
                .ok_or(IndependentSpendBundleError::Overflow)?;
        }
        let encoded_child_len = cbor_bytes_len(child_len)?;
        len = len
            .checked_add(cbor_array_len(2))
            .and_then(|value| value.checked_add(cbor_uint_len(item.ordinal as u64)))
            .and_then(|value| value.checked_add(encoded_child_len))
            .ok_or(IndependentSpendBundleError::Overflow)?;
    }
    Ok(len)
}

#[cfg(feature = "native-vault")]
fn cbor_uint_len(value: u64) -> usize {
    match value {
        0..=23 => 1,
        24..=0xff => 2,
        0x100..=0xffff => 3,
        0x1_0000..=0xffff_ffff => 5,
        _ => 9,
    }
}

#[cfg(feature = "native-vault")]
fn cbor_array_len(count: usize) -> usize {
    cbor_uint_len(count as u64)
}

#[cfg(feature = "native-vault")]
fn cbor_bytes_len(count: usize) -> Result<usize, IndependentSpendBundleError> {
    cbor_uint_len(count as u64)
        .checked_add(count)
        .ok_or(IndependentSpendBundleError::Overflow)
}

#[cfg(feature = "native-vault")]
fn signature_locations(required: &[SignatureLocationV2]) -> Result<Vec<(PoolId, u32)>, SpendError> {
    required
        .iter()
        .map(|location| {
            let pool = match location.pool {
                ReviewPoolV2::Transparent => PoolId::Transparent,
                ReviewPoolV2::Orchard => PoolId::Orchard,
                ReviewPoolV2::Ironwood => PoolId::Ironwood,
                ReviewPoolV2::Sapling => return Err(SpendError::UnsupportedInputPool),
            };
            Ok((pool, location.action_index))
        })
        .collect()
}

#[cfg(feature = "native-vault")]
fn verify_locations(
    signatures: &[vault_protocol::ActionSignature],
    expected: &[(PoolId, u32)],
) -> Result<(), SpendError> {
    if signatures.len() != expected.len()
        || signatures
            .iter()
            .zip(expected)
            .any(|(actual, expected)| (actual.pool, actual.action_index) != *expected)
    {
        return Err(SpendError::ReviewBinding);
    }
    Ok(())
}

#[cfg(feature = "native-vault")]
struct ZeroizingBundleResponse(Option<IndependentSpendBundleResponse>);

#[cfg(feature = "native-vault")]
impl ZeroizingBundleResponse {
    fn new(response: IndependentSpendBundleResponse) -> Self {
        Self(Some(response))
    }

    fn get(&self) -> &IndependentSpendBundleResponse {
        self.0.as_ref().expect("response owner is armed")
    }

    fn get_mut(&mut self) -> &mut IndependentSpendBundleResponse {
        self.0.as_mut().expect("response owner is armed")
    }

    fn into_inner(mut self) -> IndependentSpendBundleResponse {
        self.0.take().expect("response owner is armed")
    }
}

#[cfg(feature = "native-vault")]
impl Drop for ZeroizingBundleResponse {
    fn drop(&mut self) {
        if let Some(response) = &mut self.0 {
            zeroize_bundle_response(response);
        }
    }
}

#[cfg(feature = "native-vault")]
fn zeroize_bundle_response(response: &mut IndependentSpendBundleResponse) {
    for item in &mut response.items {
        zeroize_response(&mut item.response);
    }
}

#[cfg(feature = "native-vault")]
fn zeroize_response(response: &mut IndependentSpendResponse) {
    let IndependentSpendResponse::Signing(value) = response;
    let signatures = &mut value.signatures;
    zeroize_signatures(signatures);
}

#[cfg(feature = "native-vault")]
fn zeroize_signatures(signatures: &mut [vault_protocol::ActionSignature]) {
    for signature in signatures {
        signature.signature.zeroize();
    }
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

    let first = &request.items[0]; // The canonical nonempty item bound was checked above.
    let IndependentSpendRequest::Signing(first_request) = &first.request;
    let branch = crate::SupportedConsensusBranch::from_pczt(
        first_request.pczt(),
        PROVISIONAL_MAX_SIGNER_PCZT_BYTES,
    )
    .map_err(|error| IndependentSpendBundleError::Member {
        ordinal: first.ordinal,
        source: crate::spend_v2::spend_preflight_error(error),
    })?;
    // Every member still validates against this one exact branch below.
    let policy = SpendPolicyV2::provisional_exact(request.network, branch);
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
        || (legacy.account_commitment() != request.account_commitment
            && paired.account_commitment() != request.account_commitment)
        || legacy.orchard_fvk.to_bytes() != paired.orchard_fvk.to_bytes()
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
    let IndependentSpendRequest::Signing(request) = &item.request;
    let account = if request.account_commitment == paired.account_commitment() {
        paired
    } else {
        legacy
    };
    validate_spend_v2(policy, request, account, SpendScopeV2::Single).map_err(|source| {
        IndependentSpendBundleError::Member {
            ordinal: item.ordinal,
            source,
        }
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
        for input in item.dependency_metadata().required_inputs {
            if !spends.insert((pool_index(input.pool), input.nullifier)) {
                return Err(IndependentSpendBundleError::ConflictingSpend);
            }
        }
    }
    for (input_member, item) in items.iter().enumerate() {
        for input in item.dependency_metadata().required_inputs {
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
        encoder
            .null()
            .map_err(|_| IndependentSpendBundleError::ReviewEncoding)?;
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
    use vault_protocol::{
        AccountCapabilities, AccountExport, AccountPairingEnvelopeV1, NetworkId, RequestId,
        SeedFingerprint, SigningRequest,
    };
    #[cfg(feature = "native-vault")]
    use vault_protocol::{AccountCommitment, ActionSignature, Message, RequestDigest};
    use zcash_address::unified::{Encoding, Fvk, Ufvk};
    use zcash_keys::keys::UnifiedSpendingKey;
    use zcash_protocol::consensus::{Network, Parameters as _};
    use zip32::AccountId;

    #[cfg(feature = "native-vault")]
    use crate::native_vault::{
        VaultDraft, VaultMaterial, fresh_signing_context_derivations,
        reset_fresh_signing_context_derivations,
    };
    #[cfg(feature = "native-vault")]
    use crate::spend_v2::{bundle_sign_observer, reset_bundle_sign_observer};

    const SEED: [u8; 32] = [0; 32];

    fn contexts() -> (AccountContext, AccountContext) {
        let network = Network::TestNetwork;
        let usk = UnifiedSpendingKey::from_seed(&network, &SEED, AccountId::ZERO).unwrap();
        let full = usk.to_unified_full_viewing_key();
        let orchard = full.orchard().unwrap();
        let canonical_legacy = Ufvk::try_from_items(vec![Fvk::Orchard(orchard.to_bytes())])
            .unwrap()
            .encode(&network.network_type());
        let transparent: [u8; 65] = full.transparent().unwrap().serialize().try_into().unwrap();
        let canonical_paired = Ufvk::try_from_items(vec![
            Fvk::Orchard(orchard.to_bytes()),
            Fvk::P2pkh(transparent),
        ])
        .unwrap()
        .encode(&network.network_type());
        let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(&SEED).unwrap();
        let legacy_export = AccountExport::new(
            NetworkId::Testnet,
            0,
            SeedFingerprint::new(fingerprint.to_bytes()),
            canonical_legacy.clone(),
            AccountCapabilities::new(AccountCapabilities::LEGACY_ORDINARY_MASK).unwrap(),
        )
        .unwrap();
        let base = AccountExport::new(
            NetworkId::Testnet,
            0,
            SeedFingerprint::new(fingerprint.to_bytes()),
            canonical_paired,
            AccountCapabilities::new(AccountCapabilities::KNOWN_MASK).unwrap(),
        )
        .unwrap();
        let legacy = AccountContext::from_ufvk(
            NetworkId::Testnet,
            &canonical_legacy,
            legacy_export.account_commitment,
        )
        .unwrap();
        let paired =
            AccountContext::from_pairing_envelope(&AccountPairingEnvelopeV1::new(base).unwrap())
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
                let account = if context_at.is_some() {
                    &paired
                } else {
                    &legacy
                };
                let request = IndependentSpendRequest::Signing(
                    SigningRequest::new(
                        id,
                        NetworkId::Testnet,
                        account.account_commitment(),
                        pczt(name),
                    )
                    .unwrap(),
                );
                IndependentSpendBundleRequestItem {
                    ordinal: index as u32,
                    request,
                }
            })
            .collect();
        IndependentSpendBundleRequest::new(
            vault_protocol::independent_spend_bundle::IndependentSpendBundleId([0x44; 32]),
            NetworkId::Testnet,
            if context_at.is_some() {
                paired.account_commitment()
            } else {
                legacy.account_commitment()
            },
            items,
        )
        .unwrap()
    }

    #[cfg(feature = "native-vault")]
    fn public_vault(network: NetworkId) -> VaultMaterial {
        // Published BIP39 256-bit entropy-zero vector: 23 `abandon`, then `art`.
        let mut words = [0_u16; 24];
        words[23] = 102;
        let draft = VaultDraft::restore_for_network(&words, network).unwrap();
        let answers = draft
            .confirmation_positions()
            .iter()
            .map(|position| words[*position as usize])
            .collect::<Vec<_>>();
        draft.confirm(&answers).unwrap()
    }

    #[cfg(feature = "native-vault")]
    fn foreign_public_vault(network: NetworkId) -> VaultMaterial {
        let draft = VaultDraft::from_entropy_for_network(zeroize::Zeroizing::new([1; 32]), network)
            .unwrap();
        let words = draft.word_indices().unwrap();
        let answers = draft
            .confirmation_positions()
            .iter()
            .map(|position| words[*position as usize])
            .collect::<Vec<_>>();
        draft.confirm(&answers).unwrap()
    }

    #[cfg(feature = "native-vault")]
    fn public_producer_request(case: &str) -> SigningRequest {
        let bytes = std::fs::read(
            std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../../fixtures/native-producer-roundtrip")
                .join(case)
                .join("request.cbor"),
        )
        .unwrap();
        let Message::SigningRequest(request) = Message::decode(&bytes).unwrap() else {
            panic!("{case} request shape")
        };
        request
    }

    #[cfg(feature = "native-vault")]
    fn public_validated_bundle() -> (VaultMaterial, ValidatedIndependentSpendBundle) {
        let material = public_vault(NetworkId::Mainnet);
        let identity = material.process_viewing_identity().unwrap();
        let items = ["mainnet-maximum-no-change", "mainnet-ordinary"]
            .into_iter()
            .enumerate()
            .map(|(ordinal, case)| IndependentSpendBundleRequestItem {
                ordinal: ordinal as u32,
                request: IndependentSpendRequest::Signing(public_producer_request(case)),
            })
            .collect();
        let request = IndependentSpendBundleRequest::new(
            vault_protocol::independent_spend_bundle::IndependentSpendBundleId([0x72; 32]),
            NetworkId::Mainnet,
            identity.paired_account().account_commitment(),
            items,
        )
        .unwrap();
        let validated = validate_independent_spend_bundle(
            &request,
            identity.legacy_account(),
            identity.paired_account(),
        )
        .unwrap();
        (material, validated)
    }

    #[test]
    fn validates_external_self_and_migration_totals_for_both_child_profiles() {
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
    fn rejects_a_sapling_member_with_its_exact_ordinal() {
        let (legacy, paired) = contexts();
        assert!(matches!(
            validate_independent_spend_bundle(
                &bundle(
                    &["ordinary-positive-change", "v5-orchard-to-sapling"],
                    Some(1),
                ),
                &legacy,
                &paired,
            ),
            Err(IndependentSpendBundleError::Member {
                ordinal: 1,
                source: SpendError::UnsupportedSapling,
            })
        ));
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

    #[cfg(feature = "native-vault")]
    #[test]
    fn signs_the_complete_mixed_bundle_in_exact_order() {
        let (legacy, paired) = contexts();
        let request = bundle(
            &[
                "ordinary-positive-change",
                "scheduled-child-consolidation-0",
            ],
            Some(1),
        );
        let validated = validate_independent_spend_bundle(&request, &legacy, &paired).unwrap();
        let response = sign_independent_spend_bundle_authorized(validated, &SEED).unwrap();
        response.verify_binding(&request).unwrap();
        assert_eq!(response.items.len(), 2);
        for item in &response.items {
            let IndependentSpendResponse::Signing(signed) = &item.response;
            assert_eq!(signed.signatures.capacity(), signed.signatures.len());
            assert!(signed.signatures.windows(2).all(|pair| {
                (pair[0].pool as u8, pair[0].action_index)
                    < (pair[1].pool as u8, pair[1].action_index)
            }));
        }
        assert_eq!(response.items[0].ordinal, 0);
        assert!(matches!(
            response.items[0].response,
            IndependentSpendResponse::Signing(_)
        ));
        assert_eq!(response.items[1].ordinal, 1);
        assert!(matches!(
            response.items[1].response,
            IndependentSpendResponse::Signing(_)
        ));

        for names in [
            ["ordinary-self-payment", "scheduled-child-consolidation-0"],
            ["immediate-migration-1-inputs", "ordinary-self-payment"],
        ] {
            let request = bundle(&names, None);
            let validated = validate_independent_spend_bundle(&request, &legacy, &paired).unwrap();
            let response = sign_independent_spend_bundle_authorized(validated, &SEED).unwrap();
            response.verify_binding(&request).unwrap();
            assert_eq!(response.items.len(), 2);
        }
    }

    #[cfg(feature = "native-vault")]
    #[cfg(feature = "native-vault")]
    #[test]
    fn maximum_signature_response_has_exact_bounded_canonical_length() {
        fn assert_codec_length(response: &IndependentSpendBundleResponse) -> usize {
            let encoded = response.encode().unwrap();
            assert_eq!(canonical_response_len(response).unwrap(), encoded.len());
            assert_eq!(
                &IndependentSpendBundleResponse::decode(&encoded).unwrap(),
                response
            );
            encoded.len()
        }
        let account_commitment = AccountCommitment::new([0x21; 32]);
        let items = (0..MAX_INDEPENDENT_SPEND_BUNDLE_ITEMS)
            .map(|ordinal| IndependentSpendBundleResponseItem {
                ordinal: ordinal as u32,
                response: IndependentSpendResponse::Signing(SigningResponse {
                    request_id: RequestId::new([ordinal as u8 + 1; 32]),
                    account_commitment,
                    request_digest: RequestDigest::new([ordinal as u8 + 9; 32]),
                    review_hash: ReviewHash::new([ordinal as u8 + 13; 32]),
                    signatures: (48..64)
                        .map(|action_index| ActionSignature {
                            pool: PoolId::Ironwood,
                            action_index,
                            signature: [ordinal as u8 + 1; 64],
                        })
                        .collect(),
                }),
            })
            .collect();
        let response = IndependentSpendBundleResponse {
            bundle_id: vault_protocol::independent_spend_bundle::IndependentSpendBundleId(
                [0x31; 32],
            ),
            network: NetworkId::Mainnet,
            account_commitment,
            bundle_digest: vault_protocol::independent_spend_bundle::IndependentSpendBundleDigest(
                [0x41; 32],
            ),
            items,
        };
        assert_eq!(assert_codec_length(&response), 5_167);
        let mut at_23 = response.clone();
        let IndependentSpendResponse::Signing(first) = &mut at_23.items[0].response;
        first.signatures[0].action_index = 23;
        let at_23_len = assert_codec_length(&at_23);
        let mut at_24 = at_23;
        let IndependentSpendResponse::Signing(first) = &mut at_24.items[0].response;
        first.signatures[0].action_index = 24;
        assert_eq!(assert_codec_length(&at_24), at_23_len + 1);
        let mut too_few = response;
        too_few.items.truncate(1);
        assert!(
            matches!(canonical_response_len(&too_few), Err(IndependentSpendBundleError::Protocol(reason)) if reason == "response item count")
        );
    }

    #[cfg(feature = "native-vault")]
    #[test]
    fn revalidates_every_member_before_the_first_signature() {
        let (legacy, paired) = contexts();
        let request = bundle(
            &[
                "ordinary-positive-change",
                "scheduled-child-consolidation-0",
            ],
            Some(1),
        );
        let mut validated = validate_independent_spend_bundle(&request, &legacy, &paired).unwrap();
        validated.items[1].invalidate_review_hash_for_test();
        let mut signing_started = Vec::new();
        assert!(matches!(
            sign_independent_spend_bundle_with_observer(validated, &SEED, |ordinal| {
                signing_started.push(ordinal)
            }),
            Err(IndependentSpendBundleError::Signing { ordinal: 1, .. })
        ));
        assert!(signing_started.is_empty());
    }

    #[cfg(feature = "native-vault")]
    #[test]
    fn a_foreign_seed_returns_no_bundle_response() {
        let (legacy, paired) = contexts();
        let request = bundle(&["ordinary-positive-change", "ordinary-self-payment"], None);
        let validated = validate_independent_spend_bundle(&request, &legacy, &paired).unwrap();
        assert!(matches!(
            sign_independent_spend_bundle_authorized(validated, &[7; 32]),
            Err(IndependentSpendBundleError::Signing { ordinal: 0, .. })
        ));
    }

    #[cfg(feature = "native-vault")]
    fn native_binding(
        validated: &ValidatedIndependentSpendBundle,
    ) -> crate::native_operation::IndependentSpendBundleReviewBinding {
        crate::native_operation::IndependentSpendBundleReviewBinding::from_bytes(
            validated.request().bundle_id.0,
            validated.request().network,
            *validated.request().account_commitment.as_bytes(),
            validated.request().bundle_digest.0,
            *validated.review_hash().as_bytes(),
        )
    }

    #[cfg(feature = "native-vault")]
    #[test]
    fn native_bundle_binding_and_lease_are_exact() {
        use crate::native_operation::{
            BeginError, IndependentSpendBundleReviewBinding, NativeIndependentSpendBundleOperation,
        };

        let (legacy, paired) = contexts();
        let make_validated = || {
            let request = bundle(
                &[
                    "ordinary-positive-change",
                    "scheduled-child-consolidation-0",
                ],
                Some(1),
            );
            validate_independent_spend_bundle(&request, &legacy, &paired).unwrap()
        };

        let validated = make_validated();
        let binding = native_binding(&validated);
        let operation = NativeIndependentSpendBundleOperation::begin(validated, binding).unwrap();
        let lease = *operation.lease_bytes();
        assert_ne!(lease, [0; 32]);
        assert!(operation.matches_lease(&lease));
        let mut wrong_lease = lease;
        wrong_lease[0] ^= 1;
        assert!(!operation.matches_lease(&wrong_lease));

        for field in 0..5 {
            let validated = make_validated();
            let mut bundle_id = validated.request().bundle_id.0;
            let mut account = *validated.request().account_commitment.as_bytes();
            let mut digest = validated.request().bundle_digest.0;
            let mut review = *validated.review_hash().as_bytes();
            let mut network = validated.request().network;
            match field {
                0 => bundle_id[0] ^= 1,
                1 => {
                    network = match network {
                        NetworkId::Mainnet => NetworkId::Testnet,
                        NetworkId::Testnet => NetworkId::Mainnet,
                    }
                }
                2 => account[0] ^= 1,
                3 => digest[0] ^= 1,
                _ => review[0] ^= 1,
            }
            let wrong = IndependentSpendBundleReviewBinding::from_bytes(
                bundle_id, network, account, digest, review,
            );
            assert!(matches!(
                NativeIndependentSpendBundleOperation::begin(validated, wrong),
                Err(BeginError::BindingMismatch)
            ));
        }
    }

    #[cfg(feature = "native-vault")]
    #[test]
    fn native_bundle_rejects_a_wrong_lease_before_material_derivation() {
        use crate::native_operation::NativeIndependentSpendBundleOperation;

        let (material, validated) = public_validated_bundle();
        let binding = native_binding(&validated);
        let operation = NativeIndependentSpendBundleOperation::begin(validated, binding).unwrap();
        let mut wrong_lease = *operation.lease_bytes();
        wrong_lease[0] ^= 1;

        reset_fresh_signing_context_derivations();
        reset_bundle_sign_observer();
        assert_eq!(
            material.finish_independent_spend_bundle(operation, &wrong_lease),
            Err(crate::native_vault::VaultError::SigningFailed)
        );
        assert_eq!(fresh_signing_context_derivations(), 0);
        assert_eq!(bundle_sign_observer(), 0);
    }

    #[cfg(feature = "native-vault")]
    #[test]
    fn native_bundle_rejects_a_foreign_public_vault_without_a_response() {
        use crate::native_operation::NativeIndependentSpendBundleOperation;

        let (_, validated) = public_validated_bundle();
        let binding = native_binding(&validated);
        let operation = NativeIndependentSpendBundleOperation::begin(validated, binding).unwrap();
        let lease = *operation.lease_bytes();

        reset_fresh_signing_context_derivations();
        reset_bundle_sign_observer();
        assert_eq!(
            foreign_public_vault(NetworkId::Mainnet)
                .finish_independent_spend_bundle(operation, &lease),
            Err(crate::native_vault::VaultError::SigningFailed)
        );
        assert_eq!(fresh_signing_context_derivations(), 1);
        assert_eq!(bundle_sign_observer(), 0);
    }
}
