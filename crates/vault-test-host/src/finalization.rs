//! Online-host verification of independently transported spend signatures.

use std::collections::HashSet;

use pczt::{
    Pczt,
    roles::{
        signer::{Signer, SpendAuthSignature},
        spend_finalizer::SpendFinalizer,
        tx_extractor::TransactionExtractor,
        updater::Updater,
    },
};
use thiserror::Error;
use vault_protocol::{PoolId, ReviewHash, SigningRequest, SigningResponse};

use crate::fixture::{ActionLocation, Pool, txid_from_io_finalized_pczt};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FinalizedTransaction {
    pub bytes: Vec<u8>,
    pub txid: [u8; 32],
    pub effect_hash: [u8; 32],
}

#[derive(Debug, Error)]
pub enum HostVerificationError {
    #[error("response does not bind to the original request")]
    RequestBinding,
    #[error("response does not bind to the expected review")]
    ReviewBinding,
    #[error("response contains a duplicate signature location")]
    DuplicateSignature,
    #[error("response signature locations do not exactly match the original PCZT")]
    SignatureSetMismatch,
    #[error("unsupported signature pool")]
    UnsupportedPool,
    #[error("invalid original PCZT: {0}")]
    InvalidPczt(String),
    #[error("upstream rejected a spend authorization signature: {0}")]
    InvalidSignature(String),
    #[error("spend finalization failed: {0}")]
    SpendFinalization(String),
    #[error("transaction extraction or cryptographic verification failed: {0}")]
    TransactionExtraction(String),
    #[error("authorization changed the transaction effects")]
    EffectHashChanged,
    #[error("final transaction ID differs from the pre-authorization effect hash")]
    FinalTxidMismatch,
    #[error("final transaction serialization failed: {0}")]
    TransactionSerialization(String),
}

/// Applies a response only after independently checking both its request binding
/// and exact action set against the host's original, unredacted PCZT.
///
/// `original_pczt` must be the proven host copy. The response's action indices
/// are never trusted as an instruction about what should be signed.
pub fn verify_and_finalize(
    original_pczt: &[u8],
    request: &SigningRequest,
    expected_review_hash: ReviewHash,
    response: &SigningResponse,
) -> Result<FinalizedTransaction, HostVerificationError> {
    let recomputed_request = SigningRequest::new(
        request.request_id,
        request.network,
        request.account_commitment,
        request.pczt().to_vec(),
    )
    .map_err(|_| HostVerificationError::RequestBinding)?;
    if recomputed_request.request_digest != request.request_digest {
        return Err(HostVerificationError::RequestBinding);
    }
    response
        .verify_binding(request, expected_review_hash)
        .map_err(|error| match error {
            vault_protocol::Error::ReviewBindingMismatch => HostVerificationError::ReviewBinding,
            _ => HostVerificationError::RequestBinding,
        })?;

    let pczt = Pczt::parse(original_pczt)
        .map_err(|e| HostVerificationError::InvalidPczt(format!("{e:?}")))?;
    let request_effect_hash = request_effect_hash(request.pczt(), &pczt)?;
    let effect_hash = *txid_from_io_finalized_pczt(pczt.clone())?.as_ref();
    if request_effect_hash != effect_hash {
        return Err(HostVerificationError::EffectHashChanged);
    }
    let required = required_signature_locations(&pczt)?;
    verify_exact_signature_set(&required, response)?;

    let mut signer =
        Signer::new(pczt).map_err(|e| HostVerificationError::InvalidPczt(format!("{e:?}")))?;
    for signature in &response.signatures {
        let value_pool = match signature.pool {
            PoolId::Orchard => orchard::ValuePool::Orchard,
            PoolId::Ironwood => orchard::ValuePool::Ironwood,
            PoolId::Transparent | PoolId::Sapling => {
                return Err(HostVerificationError::UnsupportedPool);
            }
        };
        let action_index = usize::try_from(signature.action_index)
            .map_err(|_| HostVerificationError::SignatureSetMismatch)?;
        signer
            .apply_orchard_spend_auth_signature(&SpendAuthSignature::from_parts(
                value_pool,
                action_index,
                signature.signature,
            ))
            .map_err(|e| HostVerificationError::InvalidSignature(format!("{e:?}")))?;
    }

    let signed = signer.finish();
    let signed_effect_hash = *txid_from_io_finalized_pczt(signed.clone())?.as_ref();
    if signed_effect_hash != effect_hash {
        return Err(HostVerificationError::EffectHashChanged);
    }
    let finalized = SpendFinalizer::new(signed)
        .finalize_spends()
        .map_err(|e| HostVerificationError::SpendFinalization(format!("{e:?}")))?;
    let transaction = TransactionExtractor::new(finalized)
        .extract()
        .map_err(|e| HostVerificationError::TransactionExtraction(format!("{e:?}")))?;
    let txid = *transaction.txid().as_ref();
    if txid != effect_hash {
        return Err(HostVerificationError::FinalTxidMismatch);
    }
    let mut bytes = Vec::new();
    transaction
        .write(&mut bytes)
        .map_err(|e| HostVerificationError::TransactionSerialization(e.to_string()))?;

    Ok(FinalizedTransaction {
        bytes,
        txid,
        effect_hash,
    })
}

fn request_effect_hash(
    request_pczt: &[u8],
    original: &Pczt,
) -> Result<[u8; 32], HostVerificationError> {
    let mut request = Pczt::parse(request_pczt)
        .map_err(|e| HostVerificationError::InvalidPczt(format!("request parse: {e:?}")))?;
    let anchor_bytes =
        original.ironwood().anchor().as_ref().ok_or_else(|| {
            HostVerificationError::InvalidPczt("original anchor missing".to_string())
        })?;
    let anchor = Option::from(orchard::Anchor::from_bytes(*anchor_bytes)).ok_or_else(|| {
        HostVerificationError::InvalidPczt("original anchor is invalid".to_string())
    })?;
    request = Updater::new(request)
        .set_ironwood_anchor(anchor)
        .map_err(|e| HostVerificationError::InvalidPczt(format!("restore anchor: {e:?}")))?
        .finish();
    request
        .resolve_fields()
        .map_err(|e| HostVerificationError::InvalidPczt(format!("resolve request: {e}")))?;
    Ok(*txid_from_io_finalized_pczt(request)?.as_ref())
}

fn required_signature_locations(pczt: &Pczt) -> Result<Vec<ActionLocation>, HostVerificationError> {
    let orchard = pczt
        .orchard()
        .actions()
        .iter()
        .enumerate()
        .filter(|(_, action)| action.spend().spend_auth_sig().is_none())
        .map(|(action_index, _)| ActionLocation {
            pool: Pool::Orchard,
            action_index: action_index as u32,
        });
    let ironwood = pczt
        .ironwood()
        .actions()
        .iter()
        .enumerate()
        .filter(|(_, action)| action.spend().spend_auth_sig().is_none())
        .map(|(action_index, _)| ActionLocation {
            pool: Pool::Ironwood,
            action_index: action_index as u32,
        });
    Ok(orchard.chain(ironwood).collect())
}

fn verify_exact_signature_set(
    required: &[ActionLocation],
    response: &SigningResponse,
) -> Result<(), HostVerificationError> {
    let supplied = response
        .signatures
        .iter()
        .map(|signature| match signature.pool {
            PoolId::Orchard => Ok(ActionLocation {
                pool: Pool::Orchard,
                action_index: signature.action_index,
            }),
            PoolId::Ironwood => Ok(ActionLocation {
                pool: Pool::Ironwood,
                action_index: signature.action_index,
            }),
            PoolId::Transparent | PoolId::Sapling => Err(HostVerificationError::UnsupportedPool),
        })
        .collect::<Result<Vec<_>, _>>()?;
    let supplied_set = supplied.iter().copied().collect::<HashSet<_>>();
    if supplied_set.len() != supplied.len() {
        return Err(HostVerificationError::DuplicateSignature);
    }
    let required_set = required.iter().copied().collect::<HashSet<_>>();
    if supplied_set != required_set {
        return Err(HostVerificationError::SignatureSetMismatch);
    }
    Ok(())
}
