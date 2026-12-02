use std::collections::BTreeSet;

use orchard::keys::SpendAuthorizingKey;
use pczt::{Pczt, roles::signer::Signer};
use vault_core::spend::{ReviewPool, SignatureLocation, SpendError, ValidatedSpend};
use vault_protocol::{
    ActionSignature, PoolId, RequestDigest, RequestId, ReviewHash, SigningResponse,
};

use crate::transparent_inputs::{TransparentChildId, sign_transparent_inputs_prepared};
#[cfg(test)]
use crate::{derive_matching_spending_key, transparent_inputs::sign_transparent_inputs};

#[path = "spend/sapling.rs"]
mod sapling_spend;
pub(crate) use sapling_spend::SaplingKeyScope;

#[cfg(test)]
pub(crate) fn sign_fixture_member(
    validated: ValidatedSpend,
    seed: &[u8],
) -> Result<SigningResponse, SpendError> {
    if validated
        .required_signatures()
        .iter()
        .any(|location| location.pool == ReviewPool::Sapling)
    {
        return Err(SpendError::WrongRequestProfile);
    }
    revalidate_validated_spend(&validated)?;
    let signed = sign_revalidated_spend(validated, seed)?;
    SigningResponse::new(
        signed.request_id,
        signed.account_commitment,
        signed.request_digest,
        signed.review_hash,
        signed.signatures,
    )
    .map_err(|e| SpendError::Protocol(e.to_string()))
}

#[cfg(any(test, feature = "native-vault"))]
pub(crate) struct SignedSpend {
    #[cfg(test)]
    pub(crate) request_id: RequestId,
    #[cfg(test)]
    pub(crate) account_commitment: vault_protocol::AccountCommitment,
    #[cfg(test)]
    pub(crate) request_digest: RequestDigest,
    #[cfg(test)]
    pub(crate) review_hash: ReviewHash,
    pub(crate) signatures: Vec<ActionSignature>,
}

#[cfg(feature = "native-vault")]
pub(crate) fn sign_revalidated_spend_prepared(
    validated: ValidatedSpend,
    keys: &crate::native_vault::PreparedOperationSigningKeys,
) -> Result<SignedSpend, SpendError> {
    let sk = keys
        .orchard_spending_key()
        .map_err(|_| SpendError::SeedMismatch)?;
    let ask = SpendAuthorizingKey::from(&sk);
    let mut pczt =
        Pczt::parse(validated.pczt()).map_err(|e| SpendError::Parse(format!("{e:?}")))?;
    pczt.resolve_fields()
        .map_err(|e| SpendError::InvalidCommitment(format!("field resolution: {e}")))?;
    let transparent_signatures = match validated.transparent_context() {
        Some(context) => sign_transparent_inputs_prepared(
            validated.account_context().network(),
            &pczt,
            context,
            validated.account_context(),
            &validated.review().transparent_inputs,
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

#[cfg(test)]
fn sign_revalidated_spend(
    validated: ValidatedSpend,
    seed: &[u8],
) -> Result<SignedSpend, SpendError> {
    let sk = derive_matching_spending_key(validated.account_context(), seed)
        .map_err(|_| SpendError::SeedMismatch)?;
    let ask = SpendAuthorizingKey::from(&sk);
    let mut pczt =
        Pczt::parse(validated.pczt()).map_err(|e| SpendError::Parse(format!("{e:?}")))?;
    pczt.resolve_fields()
        .map_err(|e| SpendError::InvalidCommitment(format!("field resolution: {e}")))?;
    let transparent_signatures = match validated.transparent_context() {
        Some(context) => sign_transparent_inputs(
            validated.account_context().network(),
            &pczt,
            context,
            validated.account_context(),
            &validated.review().transparent_inputs,
            seed,
        )
        .map_err(|error| SpendError::TransparentInput(error.to_string()))?,
        None => Vec::new(),
    };
    finish_revalidated_spend(validated, pczt, &ask, transparent_signatures, Vec::new())
}

#[cfg(any(test, feature = "native-vault"))]
fn finish_revalidated_spend(
    validated: ValidatedSpend,
    pczt: Pczt,
    ask: &SpendAuthorizingKey,
    transparent_signatures: Vec<crate::transparent_inputs::TransparentInputSignature>,
    sapling_signatures: Vec<ActionSignature>,
) -> Result<SignedSpend, SpendError> {
    let other_required: Vec<_> = validated
        .review()
        .required_signatures
        .iter()
        .filter(|location| location.pool != ReviewPool::Sapling)
        .cloned()
        .collect();
    let expected_sapling = validated.review().required_signatures.len() - other_required.len();
    if sapling_signatures.len() != expected_sapling {
        return Err(SpendError::WrongRequestProfile);
    }
    let signed = sign_shielded_actions(pczt, &other_required, ask)?;
    let mut signatures = Vec::with_capacity(validated.review().required_signatures.len());
    for location in &validated.review().required_signatures {
        let signature = if location.pool == ReviewPool::Transparent {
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
        } else if location.pool == ReviewPool::Sapling {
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

    Ok(SignedSpend {
        #[cfg(test)]
        request_id: *validated.request_id(),
        #[cfg(test)]
        account_commitment: validated.account_commitment(),
        #[cfg(test)]
        request_digest: *validated.request_digest(),
        #[cfg(test)]
        review_hash: *validated.review_hash(),
        signatures,
    })
}

/// Shared signing primitive for already fully revalidated member purposes.
/// Admission and fresh selected-account verification remain with the owner.
#[cfg(any(test, feature = "native-vault"))]
pub(crate) fn sign_shielded_actions(
    pczt: Pczt,
    required: &[SignatureLocation],
    ask: &SpendAuthorizingKey,
) -> Result<Pczt, SpendError> {
    let mut signer = Signer::new(pczt).map_err(|e| SpendError::Signing(format!("{e:?}")))?;
    for location in required {
        match location.pool {
            ReviewPool::Orchard => signer
                .sign_orchard(location.action_index as usize, ask)
                .map_err(|e| SpendError::Signing(format!("{e:?}")))?,
            ReviewPool::Ironwood => signer
                .sign_ironwood(location.action_index as usize, ask)
                .map_err(|e| SpendError::Signing(format!("{e:?}")))?,
            ReviewPool::Transparent => {} // Signed and bound independently above.
            ReviewPool::Sapling => {
                return Err(SpendError::UnsupportedInputPool);
            }
        }
    }
    Ok(signer.finish())
}

#[cfg(any(test, feature = "native-vault"))]
pub(crate) fn shielded_action_signature(
    signed: &Pczt,
    location: &SignatureLocation,
) -> Result<ActionSignature, SpendError> {
    let bundle = match location.pool {
        ReviewPool::Orchard => signed.orchard(),
        ReviewPool::Ironwood => signed.ironwood(),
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
        pool: match location.pool {
            ReviewPool::Orchard => PoolId::Orchard,
            ReviewPool::Ironwood => PoolId::Ironwood,
            ReviewPool::Transparent => PoolId::Transparent,
            ReviewPool::Sapling => PoolId::Sapling,
        },
        action_index: location.action_index,
        signature,
    })
}
