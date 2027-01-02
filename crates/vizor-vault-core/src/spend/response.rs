//! Verify returned signatures against the exact request and its approved review.

use super::{ReviewPool, SignatureLocation, SpendError, ValidatedSpend, v7};
use crate::transparent_inputs::verify_transparent_input_signature;
use pczt::{
    Pczt,
    roles::{signer::Signer, verifier::Verifier},
};
use vizor_vault_protocol::{PoolId, SigningResponse};

/// Verifies an exact child response against the validator-owned Compact PCZT
/// and retained facts. This grants no signing or original-PCZT application
/// authority and returns no partially verified signature set.
#[cfg(test)]
pub(crate) fn verify_spend_response(
    validated: &ValidatedSpend,
    response: &SigningResponse,
) -> Result<(), SpendError> {
    verify_response_inner(validated, response, None)
}

impl ValidatedSpend {
    pub(crate) fn verify_response(&mut self, response: &SigningResponse) -> Result<(), SpendError> {
        let resolved = self.response_pczt.take();
        verify_response_inner(self, response, resolved.map(|pczt| *pczt))
    }
}

fn verify_response_inner(
    validated: &ValidatedSpend,
    response: &SigningResponse,
    resolved: Option<Pczt>,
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
        if signature.pool != PoolId::from(required.pool)
            || signature.action_index != required.action_index
        {
            return Err(SpendError::ReviewBinding);
        }
    }

    if validated.is_v7() {
        return v7::verify_response(validated, response);
    }
    let pczt = match resolved {
        Some(pczt) => pczt,
        None => Pczt::parse(&validated.exact_pczt)
            .map_err(|error| SpendError::Parse(format!("{error:?}")))?,
    };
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
                            &signature
                                .compact()
                                .map_err(|_| pczt::roles::verifier::SaplingError::Custom(()))?
                                .into(),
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
    let signer = Signer::new(pczt).map_err(|error| SpendError::Signing(format!("{error:?}")))?;
    if signer.shielded_sighash() != *validated.shielded_sighash() {
        return Err(SpendError::ReviewBinding);
    }
    let pczt = signer.finish();
    for (signature, required) in response
        .signatures
        .iter()
        .zip(&validated.review.required_signatures)
    {
        match required.pool {
            ReviewPool::Transparent => {
                let reviewed = validated
                    .review
                    .transparent_inputs
                    .iter()
                    .find(|input| input.action_index == required.action_index)
                    .ok_or(SpendError::MissingSignature {
                        pool: required.pool,
                        action_index: required.action_index,
                    })?;
                verify_transparent_input_signature(
                    reviewed,
                    &signature.compact().map_err(|_| SpendError::ReviewBinding)?,
                )
                .map_err(|error| SpendError::TransparentInput(error.to_string()))?;
            }
            ReviewPool::Orchard | ReviewPool::Ironwood => {
                verify_shielded_signature(
                    &pczt,
                    required,
                    validated.shielded_sighash(),
                    signature.compact().map_err(|_| SpendError::ReviewBinding)?,
                )?;
            }
            ReviewPool::QuantumSafe => return Err(SpendError::ReviewBinding),
            ReviewPool::Sapling => {} // Non-mutating original-PCZT check above.
        }
    }
    Ok(())
}

// Admission verified the randomized key against the selected account. Check
// the response on that exact action without requiring the prover's FVK.
pub(crate) fn verify_shielded_signature(
    pczt: &Pczt,
    location: &SignatureLocation,
    sighash: &[u8; 32],
    signature: [u8; 64],
) -> Result<(), SpendError> {
    use orchard::primitives::redpallas::{SpendAuth, VerificationKey};
    let bundle = match location.pool {
        ReviewPool::Orchard => pczt.orchard(),
        ReviewPool::Ironwood => pczt.ironwood(),
        _ => return Err(SpendError::ReviewBinding),
    };
    let spend = bundle
        .actions()
        .get(location.action_index as usize)
        .ok_or(SpendError::ReviewBinding)?
        .spend();
    if spend.spend_auth_sig().is_some() {
        return Err(SpendError::ReviewBinding);
    }
    VerificationKey::<SpendAuth>::try_from(*spend.rk())
        .and_then(|rk| rk.verify(sighash, &signature.into()))
        .map_err(|_| SpendError::Signing("invalid shielded signature".to_owned()))
}
