//! Online-only final transaction verification for native-producer captures.
//!
//! The offline signer never loads proving parameters or extracts transactions.
//! This module accepts a separately supplied proven copy of the retained PCZT,
//! proves that only proof fields were added, applies an already-bound response,
//! and asks the pinned PCZT extractor to verify every proof and signature.

use std::{
    collections::{BTreeMap, BTreeSet},
    fs::File,
    io::Read,
    path::Path,
};

use anyhow::{Context, Result, ensure};
use pczt::{
    Pczt,
    roles::{
        prover::Prover,
        redactor::Redactor,
        signer::{Signer, SpendAuthSignature, extract_orchard_spend_auth_signatures},
        spend_finalizer::SpendFinalizer,
        tx_extractor::TransactionExtractor,
    },
};
use vault_protocol::{ActionSignature, Message, PoolId};

use crate::{
    fixture::txid_from_io_finalized_pczt,
    native_producer_spend_fixture::{
        NativeProducerProfile, NativeProducerRequest, validate_fixture, verify_response,
    },
};

const MAX_PROVEN_ORIGINAL_BYTES: usize = 128 * 1024;
const VIZOR_OWNER_KEY: &str = "vizor:send-lock-owner-v1";

type SignatureLocation = (u8, usize);
type SignatureMap = BTreeMap<SignatureLocation, [u8; 64]>;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FinalizedNativeProducerTransaction {
    pub profile: NativeProducerProfile,
    pub bytes: Vec<u8>,
    pub txid: [u8; 32],
    pub effect_hash: [u8; 32],
    pub signature_count: usize,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FinalizedProvenTransaction {
    pub bytes: Vec<u8>,
    pub txid: [u8; 32],
    pub effect_hash: [u8; 32],
    pub signature_count: usize,
}

pub fn read_proven_original(path: &Path) -> Result<Vec<u8>> {
    let mut file = File::open(path).with_context(|| format!("open {}", path.display()))?;
    let mut bytes = Vec::with_capacity(MAX_PROVEN_ORIGINAL_BYTES + 1);
    file.by_ref()
        .take(MAX_PROVEN_ORIGINAL_BYTES as u64 + 1)
        .read_to_end(&mut bytes)?;
    ensure!(
        bytes.len() <= MAX_PROVEN_ORIGINAL_BYTES,
        "proven original exceeds online PCZT bound"
    );
    Ok(bytes)
}

pub fn read_native_producer_response(path: &Path) -> Result<Vec<u8>> {
    crate::read_captured_response(path)
}

/// Finalizes an exact captured native-producer response against a legitimate,
/// separately transported proven copy of its retained original PCZT.
pub fn verify_and_finalize_native_producer(
    profile: NativeProducerProfile,
    response_bytes: &[u8],
    proven_original: &[u8],
) -> Result<FinalizedNativeProducerTransaction> {
    let authorization = verify_response(profile, response_bytes)?;
    let signatures = response_signatures(profile, response_bytes)?;
    let finalized = verify_and_finalize_bound_proven_original(
        profile.original_pczt(),
        proven_original,
        &signatures,
        authorization.effect_hash,
    )?;
    Ok(FinalizedNativeProducerTransaction {
        profile,
        bytes: finalized.bytes,
        txid: finalized.txid,
        effect_hash: finalized.effect_hash,
        signature_count: finalized.signature_count,
    })
}

/// Verifies and extracts a proven transaction after a profile-specific host
/// verifier has bound `signatures` and `expected_effect_hash` to its account,
/// request, review, and retained original. This host-only primitive does not
/// establish those authorization facts by itself.
pub fn verify_and_finalize_bound_proven_original(
    retained_original: &[u8],
    proven_original: &[u8],
    signatures: &[ActionSignature],
    expected_effect_hash: [u8; 32],
) -> Result<FinalizedProvenTransaction> {
    ensure!(
        retained_original.len() <= MAX_PROVEN_ORIGINAL_BYTES,
        "retained original exceeds online PCZT bound"
    );
    ensure!(
        proven_original.len() <= MAX_PROVEN_ORIGINAL_BYTES,
        "proven original exceeds online PCZT bound"
    );

    let original = Pczt::parse(retained_original)
        .map_err(|error| anyhow::anyhow!("parse retained original PCZT: {error:?}"))?;
    let proven = Pczt::parse(proven_original)
        .map_err(|error| anyhow::anyhow!("parse proven original PCZT: {error:?}"))?;
    ensure_bound_owner_marker(&original)?;
    ensure_bound_owner_marker(&proven)?;
    ensure_proof_only_enrichment(&original, &proven)?;
    ensure_required_proofs(&proven)?;

    let original_effect = *txid_from_io_finalized_pczt(original.clone())?.as_ref();
    let proven_effect = *txid_from_io_finalized_pczt(proven.clone())?.as_ref();
    ensure!(
        original_effect == expected_effect_hash && proven_effect == original_effect,
        "proven original changes transaction effects"
    );
    ensure!(
        signature_map(&proven) == signature_map(&original),
        "proven original changes baseline spend authorizations"
    );

    let missing = missing_signature_locations(&proven);
    let supplied = protocol_signature_map(signatures)?;
    ensure!(
        supplied.keys().copied().collect::<BTreeSet<_>>() == missing,
        "response does not exactly fill the proven original signature set"
    );
    let baseline = signature_map(&proven);
    ensure!(
        supplied
            .keys()
            .all(|location| !baseline.contains_key(location)),
        "response replaces a proven-original preauthorization"
    );

    let mut signer = Signer::new(proven)
        .map_err(|error| anyhow::anyhow!("open proven original signer: {error:?}"))?;
    for signature in signatures {
        let value_pool = match signature.pool {
            PoolId::Orchard => orchard::ValuePool::Orchard,
            PoolId::Ironwood => orchard::ValuePool::Ironwood,
            PoolId::Transparent | PoolId::Sapling => {
                anyhow::bail!("unsupported response signature pool")
            }
        };
        signer
            .apply_orchard_spend_auth_signature(&SpendAuthSignature::from_parts(
                value_pool,
                usize::try_from(signature.action_index).context("signature action index")?,
                signature.signature,
            ))
            .map_err(|error| anyhow::anyhow!("invalid spend authorization: {error:?}"))?;
    }
    let signed = signer.finish();
    let mut expected = baseline;
    for (location, signature) in supplied {
        ensure!(expected.insert(location, signature).is_none());
    }
    ensure!(
        signature_map(&signed) == expected,
        "signed proven PCZT signature set differs"
    );
    ensure!(
        *txid_from_io_finalized_pczt(signed.clone())?.as_ref() == original_effect,
        "signing changes transaction effects"
    );

    let finalized = SpendFinalizer::new(signed)
        .finalize_spends()
        .map_err(|error| anyhow::anyhow!("spend finalization failed: {error:?}"))?;
    let transaction = TransactionExtractor::new(finalized)
        .extract()
        .map_err(|error| anyhow::anyhow!("proof or transaction verification failed: {error:?}"))?;
    let txid = *transaction.txid().as_ref();
    ensure!(
        txid == original_effect,
        "final transaction ID changes effects"
    );
    let mut bytes = Vec::new();
    transaction.write(&mut bytes)?;

    Ok(FinalizedProvenTransaction {
        bytes,
        txid,
        effect_hash: original_effect,
        signature_count: signatures.len(),
    })
}

/// Independently verifies a producer-supplied signed-and-proven diagnostic.
///
/// `signed_proven` must equal the already-bound `retained_signed` after only
/// proof fields are removed. The transaction is then finalized and extracted
/// with the pinned Orchard and Ironwood verifier, so neither matching effects nor
/// matching spend-authorization locations can stand in for proof validation.
pub fn verify_bound_signed_proven(
    retained_signed: &[u8],
    signed_proven: &[u8],
    expected_effect_hash: [u8; 32],
) -> Result<FinalizedProvenTransaction> {
    ensure!(
        retained_signed.len() <= MAX_PROVEN_ORIGINAL_BYTES,
        "retained signed PCZT exceeds online PCZT bound"
    );
    ensure!(
        signed_proven.len() <= MAX_PROVEN_ORIGINAL_BYTES,
        "signed proven PCZT exceeds online PCZT bound"
    );
    let signed = Pczt::parse(retained_signed)
        .map_err(|error| anyhow::anyhow!("parse retained signed PCZT: {error:?}"))?;
    let proven = Pczt::parse(signed_proven)
        .map_err(|error| anyhow::anyhow!("parse signed proven PCZT: {error:?}"))?;
    ensure_bound_owner_marker(&signed)?;
    ensure_bound_owner_marker(&proven)?;
    ensure_proof_only_enrichment(&signed, &proven)?;
    ensure_required_proofs(&proven)?;
    ensure!(
        signature_map(&signed) == signature_map(&proven),
        "signed proven PCZT changes spend authorizations"
    );
    let signature_count = signature_map(&signed).len();
    let signed_effect = *txid_from_io_finalized_pczt(signed)?.as_ref();
    let proven_effect = *txid_from_io_finalized_pczt(proven.clone())?.as_ref();
    ensure!(
        signed_effect == expected_effect_hash && proven_effect == signed_effect,
        "signed proven PCZT changes transaction effects"
    );

    let finalized = SpendFinalizer::new(proven)
        .finalize_spends()
        .map_err(|error| anyhow::anyhow!("signed proven spend finalization failed: {error:?}"))?;
    let transaction = TransactionExtractor::new(finalized)
        .extract()
        .map_err(|error| {
            anyhow::anyhow!("signed proven proof or transaction verification failed: {error:?}")
        })?;
    let txid = *transaction.txid().as_ref();
    ensure!(
        txid == expected_effect_hash,
        "signed proven transaction ID changes effects"
    );
    let mut bytes = Vec::new();
    transaction.write(&mut bytes)?;
    Ok(FinalizedProvenTransaction {
        bytes,
        txid,
        effect_hash: expected_effect_hash,
        signature_count,
    })
}

fn ensure_bound_owner_marker(pczt: &Pczt) -> Result<()> {
    let proprietary = pczt.global().proprietary();
    let marker = proprietary
        .get(VIZOR_OWNER_KEY)
        .context("PCZT owner marker is missing")?;
    ensure!(!marker.is_empty(), "PCZT owner marker is empty");
    Ok(())
}

fn ensure_proof_only_enrichment(original: &Pczt, proven: &Pczt) -> Result<()> {
    ensure!(
        proofless_bytes(original.clone())? == proofless_bytes(proven.clone())?,
        "proven original changes fields outside proofs"
    );
    Ok(())
}

fn proofless_bytes(pczt: Pczt) -> Result<Vec<u8>> {
    Redactor::new(pczt)
        .redact_orchard_with(|mut bundle| bundle.clear_zkproof())
        .redact_ironwood_with(|mut bundle| bundle.clear_zkproof())
        .finish()
        .serialize()
        .map_err(|error| anyhow::anyhow!("serialize proofless PCZT: {error:?}"))
}

fn ensure_required_proofs(pczt: &Pczt) -> Result<()> {
    ensure!(
        pczt.sapling().spends().is_empty() && pczt.sapling().outputs().is_empty(),
        "Sapling is not supported by this Vault verifier"
    );
    let prover = Prover::new(pczt.clone());
    ensure!(
        !prover.requires_orchard_proof(),
        "proven original is missing an Orchard proof"
    );
    ensure!(
        !prover.requires_ironwood_proof(),
        "proven original is missing an Ironwood proof"
    );
    Ok(())
}

fn response_signatures(
    profile: NativeProducerProfile,
    bytes: &[u8],
) -> Result<Vec<ActionSignature>> {
    let fixture = validate_fixture(profile)?;
    match (
        &fixture.request,
        Message::decode_for_ur_type(vault_protocol::UrMessageType::SignResponse.as_str(), bytes)?,
    ) {
        (NativeProducerRequest::Legacy(_), Message::SigningResponse(response)) => {
            Ok(response.signatures)
        }
        _ => anyhow::bail!("{} response has the wrong message kind", profile.label()),
    }
}

fn protocol_signature_map(signatures: &[ActionSignature]) -> Result<SignatureMap> {
    let mut result = SignatureMap::new();
    for signature in signatures {
        let pool = match signature.pool {
            PoolId::Orchard => PoolId::Orchard as u8,
            PoolId::Ironwood => PoolId::Ironwood as u8,
            PoolId::Transparent | PoolId::Sapling => anyhow::bail!("unsupported signature pool"),
        };
        ensure!(
            result
                .insert(
                    (pool, usize::try_from(signature.action_index)?),
                    signature.signature
                )
                .is_none(),
            "duplicate response signature location"
        );
    }
    Ok(result)
}

fn signature_map(pczt: &Pczt) -> SignatureMap {
    extract_orchard_spend_auth_signatures(pczt)
        .into_iter()
        .map(|signature| {
            let pool = match signature.value_pool() {
                orchard::ValuePool::Orchard => PoolId::Orchard as u8,
                orchard::ValuePool::Ironwood => PoolId::Ironwood as u8,
            };
            ((pool, signature.action_index()), *signature.signature())
        })
        .collect()
}

fn missing_signature_locations(pczt: &Pczt) -> BTreeSet<SignatureLocation> {
    let orchard = pczt
        .orchard()
        .actions()
        .iter()
        .enumerate()
        .filter(|(_, action)| action.spend().spend_auth_sig().is_none())
        .map(|(index, _)| (PoolId::Orchard as u8, index));
    let ironwood = pczt
        .ironwood()
        .actions()
        .iter()
        .enumerate()
        .filter(|(_, action)| action.spend().spend_auth_sig().is_none())
        .map(|(index, _)| (PoolId::Ironwood as u8, index));
    orchard.chain(ironwood).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use vault_core::spend_v2::sign_spend_v2;

    fn signed(profile: NativeProducerProfile) -> Vec<u8> {
        let fixture = validate_fixture(profile).unwrap();
        match fixture.request {
            NativeProducerRequest::Legacy(_) => Message::SigningResponse(
                sign_spend_v2(
                    fixture.validated.authorize_for_test(),
                    &crate::fixture::SYNTHETIC_VAULT_SEED,
                )
                .unwrap(),
            )
            .encode()
            .unwrap(),
        }
    }

    #[test]
    fn unproven_and_foreign_originals_cannot_enter_extraction() {
        for profile in NativeProducerProfile::ALL {
            let original = Pczt::parse(profile.original_pczt()).unwrap();
            let error = ensure_required_proofs(&original).unwrap_err();
            assert!(error.to_string().contains("missing"));
        }
        let foreign = Pczt::parse(include_bytes!(
            "../../../fixtures/ordinary-send/proven.pczt"
        ))
        .unwrap();
        let original = Pczt::parse(NativeProducerProfile::MaximumNoChange.original_pczt()).unwrap();
        assert!(ensure_proof_only_enrichment(&original, &foreign).is_err());
    }

    #[test]
    fn changed_nonproof_field_is_not_a_proven_original() {
        let profile = NativeProducerProfile::MaximumNoChange;
        let original = Pczt::parse(profile.original_pczt()).unwrap();
        let changed = pczt::roles::updater::Updater::new(original.clone())
            .update_global_with(|mut global| {
                global.set_proprietary("vizor:foreign".to_owned(), vec![1]);
            })
            .finish();
        assert!(ensure_proof_only_enrichment(&original, &changed).is_err());
        assert!(verify_response(profile, &signed(profile)).is_ok());
    }

    #[test]
    fn sapling_originals_are_rejected_instead_of_loading_parameters() {
        let pczt = Pczt::parse(include_bytes!(
            "../../../fixtures/producer-contract/v5-orchard-to-sapling/base.pczt"
        ))
        .unwrap();
        let error = ensure_required_proofs(&pczt).unwrap_err();
        assert!(error.to_string().contains("Sapling is not supported"));
    }
}
