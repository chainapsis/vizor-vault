//! Online-only verification against retained PCZTs for transparent operations.

use std::collections::BTreeSet;

use anyhow::{Context, Result, ensure};
use pczt::{
    Pczt,
    roles::{
        redactor::Redactor,
        signer::{Signer, SpendAuthSignature},
        spend_finalizer::SpendFinalizer,
        tx_extractor::TransactionExtractor,
        updater::Updater,
    },
};
use seal_core::{
    spend_v2::{ReviewPoolV2, SpendPolicyV2},
    transparent_operation::{TransparentOperationContext, validate_transparent_operation},
};
use seal_protocol::{PoolId, TransparentOperationRequest, TransparentOperationResponse};

/// Verifies the complete response before returning any signed retained PCZT.
/// The caller must durably checkpoint the whole returned group before submit.
pub fn verify_original_operation(
    context: &TransparentOperationContext,
    request: &TransparentOperationRequest,
    response: &TransparentOperationResponse,
    originals: &[Vec<u8>],
) -> Result<Vec<Vec<u8>>> {
    seal_protocol::Message::TransparentOperationResponse(Box::new(response.clone())).encode()?;
    let validated = validate_transparent_operation(
        SpendPolicyV2::provisional(request.network),
        request,
        context,
    )?;
    ensure!(
        response.operation_id == request.operation_id
            && response.account_commitment == request.account_commitment
            && response.context_commitment == request.context_commitment
            && response.operation_digest == request.operation_digest
            && response.review_hash == validated.review_hash(),
        "operation response binding mismatch"
    );
    ensure!(
        response.transactions.len() == request.transactions.len()
            && originals.len() == request.transactions.len(),
        "incomplete operation response/originals"
    );
    let mut signed = Vec::with_capacity(originals.len());
    for (index, (member, response)) in validated
        .members()
        .iter()
        .zip(&response.transactions)
        .enumerate()
    {
        ensure!(
            response.request_id == *member.request_id()
                && response.request_digest == *member.request_digest()
                && response.account_commitment == request.account_commitment
                && response.review_hash == *member.review_hash(),
            "member response binding mismatch"
        );
        let required = member
            .required_signatures()
            .iter()
            .map(|location| {
                (
                    match location.pool {
                        ReviewPoolV2::Transparent => PoolId::Transparent,
                        ReviewPoolV2::Orchard => PoolId::Orchard,
                        ReviewPoolV2::Ironwood => PoolId::Ironwood,
                        ReviewPoolV2::Sapling => PoolId::Sapling,
                    },
                    location.action_index,
                )
            })
            .collect::<Vec<_>>();
        ensure!(
            response
                .signatures
                .iter()
                .map(|signature| (signature.pool, signature.action_index))
                .eq(required.iter().copied()),
            "response signature set differs from reviewed inputs"
        );
        ensure!(
            originals[index].len() <= 128 * 1024,
            "retained original exceeds online budget"
        );
        let original = Pczt::parse(&originals[index])
            .map_err(|error| anyhow::anyhow!("original PCZT: {error:?}"))?;
        ensure!(
            signer_view(&original)? == request.transactions[index].pczt(),
            "request differs from the original SDK signer view"
        );
        ensure!(
            *crate::fixture::txid_from_io_finalized_pczt(original.clone())?.as_ref()
                == *member.effect_hash(),
            "original transaction effects differ"
        );
        let mut original = original;
        for input in &member.review().transparent_inputs {
            original = Updater::new(original)
                .update_transparent_with(|mut bundle| {
                    bundle.update_input_with(input.action_index as usize, |mut target| {
                        target.set_hash160_preimage(input.pubkey.to_vec());
                        Ok(())
                    })
                })
                .map_err(|error| anyhow::anyhow!("original input preimage: {error:?}"))?
                .finish();
        }
        let mut signer =
            Signer::new(original).map_err(|error| anyhow::anyhow!("original signer: {error:?}"))?;
        for signature in &response.signatures {
            let action_index = usize::try_from(signature.action_index)?;
            match signature.pool {
                PoolId::Transparent => {
                    let input = member
                        .review()
                        .transparent_inputs
                        .iter()
                        .find(|input| input.action_index == signature.action_index)
                        .context("unreviewed input")?;
                    let compact = secp256k1::ecdsa::Signature::from_compact(&signature.signature)?;
                    secp256k1::Secp256k1::verification_only().verify_ecdsa(
                        &secp256k1::Message::from_digest(input.sighash),
                        &compact,
                        &secp256k1::PublicKey::from_slice(&input.pubkey)?,
                    )?;
                    signer
                        .append_transparent_signature(action_index, compact)
                        .map_err(|error| {
                            anyhow::anyhow!("transparent original signature: {error:?}")
                        })?;
                }
                PoolId::Orchard | PoolId::Ironwood => {
                    signer
                        .apply_orchard_spend_auth_signature(&SpendAuthSignature::from_parts(
                            if signature.pool == PoolId::Orchard {
                                orchard::ValuePool::Orchard
                            } else {
                                orchard::ValuePool::Ironwood
                            },
                            action_index,
                            signature.signature,
                        ))
                        .map_err(|error| {
                            anyhow::anyhow!("shielded original signature: {error:?}")
                        })?;
                }
                PoolId::Sapling => anyhow::bail!("unsupported Sapling input"),
            }
        }
        let result = signer.finish();
        ensure!(
            *crate::fixture::txid_from_io_finalized_pczt(result.clone())?.as_ref()
                == *member.effect_hash(),
            "authorization changes transaction effects"
        );
        signed.push(
            result
                .serialize()
                .map_err(|error| anyhow::anyhow!("signed original: {error:?}"))?,
        );
    }
    Ok(signed)
}

/// A proven copy may add only proofs to each retained original. Every member's
/// proofs and signatures are verified before any final transaction is returned.
pub fn verify_and_finalize_operation(
    context: &TransparentOperationContext,
    request: &TransparentOperationRequest,
    response: &TransparentOperationResponse,
    originals: &[Vec<u8>],
    proven: &[Vec<u8>],
) -> Result<Vec<Vec<u8>>> {
    ensure!(originals.len() == proven.len(), "incomplete proven group");
    for (original, proven) in originals.iter().zip(proven) {
        ensure!(
            original.len() <= 128 * 1024 && proven.len() <= 128 * 1024,
            "online PCZT budget"
        );
        let original =
            Pczt::parse(original).map_err(|error| anyhow::anyhow!("original PCZT: {error:?}"))?;
        let proven =
            Pczt::parse(proven).map_err(|error| anyhow::anyhow!("proven PCZT: {error:?}"))?;
        ensure!(
            proofless(original)? == proofless(proven)?,
            "proven copy changes fields beyond proofs"
        );
    }
    let signed = verify_original_operation(context, request, response, proven)?;
    let mut transactions = Vec::new();
    let mut ids = BTreeSet::new();
    for (index, bytes) in signed.iter().enumerate() {
        let pczt =
            Pczt::parse(bytes).map_err(|error| anyhow::anyhow!("signed proven PCZT: {error:?}"))?;
        ensure!(
            pczt.sapling().spends().is_empty() && pczt.sapling().outputs().is_empty(),
            "Sapling finalization requires explicitly verified parameters"
        );
        let pczt = SpendFinalizer::new(pczt)
            .finalize_spends()
            .map_err(|error| anyhow::anyhow!("finalize operation spend: {error:?}"))?;
        let transaction = TransactionExtractor::new(pczt).extract().map_err(|error| {
            anyhow::anyhow!("verify operation proofs and signatures: {error:?}")
        })?;
        let expected = crate::fixture::effect_hash(request.transactions[index].pczt())?;
        ensure!(
            *transaction.txid().as_ref() == expected && ids.insert(expected),
            "transaction effects changed or duplicated"
        );
        let mut encoded = Vec::new();
        transaction.write(&mut encoded)?;
        transactions.push(encoded);
    }
    Ok(transactions)
}

fn proofless(pczt: Pczt) -> Result<Vec<u8>> {
    Redactor::new(pczt)
        .redact_sapling_with(|mut bundle| {
            bundle.redact_spends(|mut input| input.clear_zkproof());
            bundle.redact_outputs(|mut output| output.clear_zkproof());
        })
        .redact_orchard_with(|mut bundle| bundle.clear_zkproof())
        .redact_ironwood_with(|mut bundle| bundle.clear_zkproof())
        .finish()
        .serialize()
        .map_err(|error| anyhow::anyhow!("proofless PCZT: {error:?}"))
}

/// The canonical SDK transport redaction, shared with Vizor's producer path.
pub fn signer_view(original: &Pczt) -> Result<Vec<u8>> {
    use zcash_client_backend::data_api::wallet::{SignerView, redact_pczt_for_signer};
    redact_pczt_for_signer(original, SignerView::Compact)
        .serialize()
        .map_err(|error| anyhow::anyhow!("SDK signer view: {error:?}"))
}

pub fn signer_view_bytes(original: &[u8]) -> Result<Vec<u8>> {
    ensure!(
        original.len() <= 128 * 1024,
        "original exceeds the online PCZT budget"
    );
    let original =
        Pczt::parse(original).map_err(|error| anyhow::anyhow!("original PCZT: {error:?}"))?;
    signer_view(&original)
}

/// Public test material for the same account's single policy-enabled Connect QR.
pub fn vault_pairing(
    vault: &seal_core::native_vault::VaultMaterial,
) -> Result<seal_protocol::AccountPairingEnvelopeV1> {
    let base = vault
        .paired_account_export()
        .map_err(|_| anyhow::anyhow!("synthetic account export"))?;
    let base = seal_protocol::AccountExport::new(
        base.network,
        base.account_index,
        base.seed_fingerprint,
        base.canonical_ufvk,
        seal_protocol::AccountCapabilities::new(
            seal_protocol::AccountCapabilities::LEGACY_ORDINARY_MASK
                | seal_protocol::AccountCapabilities::SIGN_SHARED_SPEND_V2,
        )?,
    )?;
    vault
        .account_pairing_envelope(base)
        .map_err(|_| anyhow::anyhow!("synthetic account pairing"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use seal_core::{
        native_operation::{NativeTransparentOperation, TransparentOperationReviewBinding},
        native_vault::VaultDraft,
    };
    use seal_protocol::{NetworkId, OperationEdge, OperationTransaction, RequestId};

    const FUNDING: &[u8] =
        include_bytes!("../../seal-mobile/test-fixtures/linked-tex-native-vault/funding-base.pczt");
    const PAYMENT: &[u8] =
        include_bytes!("../../seal-mobile/test-fixtures/linked-tex-native-vault/payment-base.pczt");
    const PROVEN: &[u8] = include_bytes!(
        "../../seal-mobile/test-fixtures/linked-tex-native-vault/funding-proven.pczt"
    );

    fn signed_fixture() -> (
        TransparentOperationContext,
        TransparentOperationRequest,
        TransparentOperationResponse,
    ) {
        let mut words = [0u16; 24];
        words[23] = 102;
        let draft = VaultDraft::restore_for_network(&words, NetworkId::Testnet).unwrap();
        let answers = draft
            .confirmation_positions()
            .iter()
            .map(|position| words[*position as usize])
            .collect::<Vec<_>>();
        let vault = draft.confirm(&answers).unwrap();
        let paired = vault_pairing(&vault).unwrap();
        let context = TransparentOperationContext::from_pairing(&paired).unwrap();
        let request = TransparentOperationRequest::new(
            RequestId([0x31; 32]),
            NetworkId::Testnet,
            paired.base_account.account_commitment,
            paired.operation_context_commitment().unwrap(),
            vec![
                OperationTransaction::new(
                    RequestId([0x32; 32]),
                    signer_view(&Pczt::parse(FUNDING).unwrap()).unwrap(),
                )
                .unwrap(),
                OperationTransaction::new(
                    RequestId([0x33; 32]),
                    signer_view(&Pczt::parse(PAYMENT).unwrap()).unwrap(),
                )
                .unwrap(),
            ],
            Some(OperationEdge {
                parent_output_index: 0,
                child_input_index: 0,
            }),
            None,
        )
        .unwrap();
        let validated = validate_transparent_operation(
            SpendPolicyV2::provisional(request.network),
            &request,
            &context,
        )
        .unwrap();
        let binding = TransparentOperationReviewBinding::from_bytes(
            validated.operation_digest().0,
            *validated.review_hash().as_bytes(),
        );
        let operation = NativeTransparentOperation::begin(validated, binding).unwrap();
        let lease = *operation.lease_bytes();
        let response = vault
            .finish_transparent_operation(operation, &lease)
            .unwrap();
        (context, request, response)
    }

    #[test]
    fn native_signatures_verify_against_both_originals_and_extract_both_transactions() {
        let (context, request, response) = signed_fixture();
        let originals = vec![FUNDING.to_vec(), PAYMENT.to_vec()];
        let transactions = verify_and_finalize_operation(
            &context,
            &request,
            &response,
            &originals,
            &[PROVEN.to_vec(), PAYMENT.to_vec()],
        )
        .unwrap();
        assert_eq!(transactions.len(), 2);
        assert!(!transactions[0].is_empty());
        assert!(!transactions[1].is_empty());
    }

    #[test]
    fn rejects_incomplete_reordered_or_invalid_signature_group() {
        let (context, request, response) = signed_fixture();
        let originals = vec![FUNDING.to_vec(), PAYMENT.to_vec()];
        let mut incomplete = response.clone();
        incomplete.transactions.pop();
        assert!(verify_original_operation(&context, &request, &incomplete, &originals).is_err());
        let mut reordered = response.clone();
        reordered.transactions.reverse();
        assert!(verify_original_operation(&context, &request, &reordered, &originals).is_err());
        let mut corrupt = response;
        corrupt.transactions[1].signatures[0].signature[0] ^= 1;
        assert!(verify_original_operation(&context, &request, &corrupt, &originals).is_err());
    }

    #[test]
    fn rejects_retained_original_metadata_changes_even_when_effects_match() {
        let (context, request, response) = signed_fixture();
        let changed = Updater::new(Pczt::parse(PAYMENT).unwrap())
            .update_transparent_with(|mut bundle| {
                bundle.update_output_with(0, |mut output| {
                    output.set_user_address("changed".to_owned());
                    Ok(())
                })
            })
            .unwrap()
            .finish()
            .serialize()
            .unwrap();
        assert_eq!(
            crate::fixture::effect_hash(&changed).unwrap(),
            crate::fixture::effect_hash(PAYMENT).unwrap()
        );
        assert!(
            verify_original_operation(&context, &request, &response, &[FUNDING.to_vec(), changed])
                .is_err()
        );
    }
}
