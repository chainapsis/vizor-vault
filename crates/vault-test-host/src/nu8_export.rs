//! Experiment-only NU8 pipeline: Vault signing of a public synthetic original,
//! host application, proving and extraction, then export of the transaction and
//! the backport's digests for an independent cross-check.

use std::path::{Path, PathBuf};

use anyhow::{Context, Result, anyhow, ensure};
use pasta_curves::group::ff::PrimeField;
use pczt::{
    Pczt,
    roles::{
        prover::Prover, redactor::Redactor, signer::Signer, spend_finalizer::SpendFinalizer,
        tx_extractor::TransactionExtractor, updater::Updater,
    },
};
use serde_json::json;
use vault_core::{
    signing_account::SigningAccountContext,
    signing_round_verification::{SigningRoundLimits, prepare_round_zero},
    spend::SpendPolicy,
};
use vault_protocol::{
    NetworkId, PoolId, RequestId, SaplingProofKeyScope, SigningRequest,
    logical_manifest::{
        LogicalManifestChild, LogicalManifestRound, LogicalOperationId, LogicalSigningManifest,
    },
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};
use vault_store::native_vault::VaultDraft;
use zcash_primitives::transaction::Transaction;
use zcash_protocol::consensus::{BranchId, Network};

use crate::fixture::{signer_view_bytes, synthetic_schedule};

/// Result of the full pipeline for one original PCZT.
pub struct Nu8Signed {
    pub tx_bytes: Vec<u8>,
    pub signature_pools: Vec<PoolId>,
}

fn limits() -> SigningRoundLimits {
    SigningRoundLimits::new(40, 5120, 96, 71680, 2_787_347, 40).unwrap()
}

/// Signs `original` with the public BIP-39 test vault, verifies the response against
/// the original, applies it, proves, finalizes and extracts the transaction.
pub fn sign_prove_extract(
    network: NetworkId,
    original: &Pczt,
    sapling_params: Option<&Path>,
) -> Result<Nu8Signed> {
    let branch =
        vault_core::SupportedConsensusBranch::try_from(*original.global().consensus_branch_id())
            .map_err(|e| anyhow!("branch admission: {e:?}"))?;
    let policy = SpendPolicy::provisional_exact(network, branch);
    let mut words = [0; 24];
    words[23] = 102;
    let material = VaultDraft::restore_for_network(&words, network)
        .map_err(|e| anyhow!("restore: {e:?}"))?
        .complete_restore()
        .map_err(|e| anyhow!("restore: {e:?}"))?;
    let export = material
        .account_export()
        .map_err(|e| anyhow!("export: {e:?}"))?;
    let identity = material
        .process_viewing_identity()
        .map_err(|e| anyhow!("identity: {e:?}"))?;
    let account = SigningAccountContext::from_account_export(&export)?;
    let original_bytes = original
        .clone()
        .serialize()
        .map_err(|e| anyhow!("serialize original: {e:?}"))?;
    let child = SigningRequest::new(
        RequestId::new([0x88; 32]),
        network,
        export.account_commitment,
        signer_view_bytes(&original_bytes)?,
    )?;
    let manifest = LogicalSigningManifest::new(
        LogicalOperationId::new([0x89; 32]),
        network,
        export.account_commitment,
        vec![LogicalManifestChild::new(
            0,
            child.request_id,
            child.request_digest,
        )],
        vec![LogicalManifestRound::new(0, 0, 1)],
        vec![],
    )?;
    let request =
        SigningRoundRequest::round_zero(manifest, vec![SigningRoundRequestChild::new(0, child)])?;
    let prepared = identity
        .prepare_signing_round_zero(policy, request.clone(), limits())
        .map_err(|e| anyhow!("review: {e:?}"))?;
    let binding = prepared.review().binding();
    let operation = prepared
        .approve(binding)
        .map_err(|e| anyhow!("approve: {e:?}"))?;
    let lease = *operation.lease_bytes();
    let completed = material
        .finish_signing_round(operation, &lease)
        .map_err(|e| anyhow!("sign: {e:?}"))?;
    let verified = prepare_round_zero(&account, policy, request, limits())
        .map_err(|e| anyhow!("host prepare: {e:?}"))?
        .verify_response(completed.canonical_response())
        .map_err(|e| anyhow!("verify response against original: {e:?}"))?;
    let response = verified.response();

    // Match the original action positions after the builder's shuffle. Owned
    // change counterparts need signatures, but preauthorized padding does not.
    let unsigned_orchard = original
        .orchard()
        .actions()
        .iter()
        .enumerate()
        .filter(|(_, action)| action.spend().spend_auth_sig().is_none())
        .map(|(index, _)| index);
    let signed_orchard = response.children()[0]
        .signatures()
        .iter()
        .filter(|signature| signature.pool == PoolId::Orchard)
        .map(|signature| signature.action_index as usize);
    ensure!(
        unsigned_orchard.eq(signed_orchard),
        "Orchard signatures differ from the original unsigned actions"
    );

    let original_sighash = Signer::new(original.clone())
        .map_err(|e| anyhow!("original sighash: {e:?}"))?
        .shielded_sighash();
    let ufvk = zcash_keys::keys::UnifiedFullViewingKey::decode(
        &match network {
            NetworkId::Mainnet => Network::MainNetwork,
            NetworkId::Testnet => Network::TestNetwork,
        },
        &export.canonical_ufvk,
    )
    .map_err(|e| anyhow!("ufvk: {e:?}"))?;
    let dfvk = ufvk.sapling().context("Sapling viewing key")?;
    // Host role: attach each P2PKH input's public-key preimage so the signature can be
    // placed in a scriptSig. Candidates come from the account's public transparent key.
    let account_pubkey = ufvk.p2pkh().context("transparent viewing key")?;
    let mut preimages = Vec::new();
    for input in original.transparent().inputs() {
        let mut found = Vec::new();
        'search: for scope in [
            transparent::keys::TransparentKeyScope::EXTERNAL,
            transparent::keys::TransparentKeyScope::INTERNAL,
        ] {
            for index in 0..32u32 {
                let child = transparent::keys::NonHardenedChildIndex::from_index(index).unwrap();
                let Ok(pubkey) = account_pubkey.derive_address_pubkey(scope, child) else {
                    continue;
                };
                let spk = input.script_pubkey();
                if let transparent::address::TransparentAddress::PublicKeyHash(hash) =
                    transparent::address::TransparentAddress::from_pubkey(&pubkey)
                    && spk.len() == 25
                    && spk[3..23] == hash
                {
                    found = pubkey.serialize().to_vec();
                    break 'search;
                }
            }
        }
        preimages.push(found);
    }
    let working = Updater::new(original.clone())
        .update_transparent_with(|mut bundle| {
            for (index, preimage) in preimages.iter().enumerate() {
                if !preimage.is_empty() {
                    bundle.update_input_with(index, |mut input| {
                        input.set_hash160_preimage(preimage.clone());
                        Ok(())
                    })?;
                }
            }
            Ok(())
        })
        .map_err(|e| anyhow!("attach transparent preimages: {e:?}"))?
        .update_sapling_with(|mut bundle| {
            for index in 0..bundle.bundle().spends().len() {
                let spend = &bundle.bundle().spends()[index];
                let external = spend.verify_nullifier(Some(dfvk.fvk())).is_ok()
                    && spend.verify_rk(Some(dfvk.fvk())).is_ok();
                let (scope, fvk) = if external {
                    (SaplingProofKeyScope::External, dfvk.fvk().clone())
                } else {
                    (SaplingProofKeyScope::Internal, dfvk.to_internal_fvk())
                };
                let raw = response
                    .sapling_proof_keys()
                    .iter()
                    .find(|k| k.scope() == scope)
                    .unwrap()
                    .key_bytes();
                let nsk = Option::from(<_ as PrimeField>::from_repr(raw[32..].try_into().unwrap()))
                    .unwrap();
                let key = sapling::ProofGenerationKey {
                    ak: fvk.vk.ak.clone(),
                    nsk,
                };
                bundle.update_spend_with(index, |mut spend| spend.set_proof_generation_key(key))?;
            }
            Ok(())
        })
        .map_err(|e| anyhow!("attach verified proving keys: {e:?}"))?
        .finish();
    let mut signing = Signer::new(working).map_err(|e| anyhow!("signer: {e:?}"))?;
    let mut signature_pools = Vec::new();
    for signature in response.children()[0].signatures() {
        let index = signature.action_index as usize;
        signature_pools.push(signature.pool);
        match signature.pool {
            PoolId::Sapling => signing
                .apply_sapling_signature(index, signature.signature.into())
                .map_err(|e| anyhow!("{e:?}")),
            PoolId::Orchard => signing
                .apply_orchard_signature(index, signature.signature.into())
                .map_err(|e| anyhow!("{e:?}")),
            PoolId::Ironwood => signing
                .apply_ironwood_signature(index, signature.signature.into())
                .map_err(|e| anyhow!("{e:?}")),
            PoolId::Transparent => {
                let ecdsa = secp256k1::ecdsa::Signature::from_compact(&signature.signature)
                    .map_err(|e| anyhow!("compact ECDSA: {e:?}"))?;
                signing
                    .append_transparent_signature(index, ecdsa)
                    .map_err(|e| anyhow!("{e:?}"))
            }
        }
        .with_context(|| format!("apply {:?} signature {index}", signature.pool))?;
    }
    ensure!(
        signing.shielded_sighash() == original_sighash,
        "signature application changed sighash"
    );
    let signed = signing.finish();

    let mut prover = Prover::new(signed);
    let mut sapling_vks = None;
    if prover.requires_sapling_proofs() {
        let dir = sapling_params.context("Sapling proofs need the public Sapling parameters")?;
        let params = zcash_proofs::load_parameters(
            &dir.join("sapling-spend.params"),
            &dir.join("sapling-output.params"),
            None,
        );
        prover = prover
            .create_sapling_proofs(&params.spend_params, &params.output_params)
            .map_err(|e| anyhow!("Sapling proof: {e:?}"))?;
        sapling_vks = Some((
            params.spend_params.verifying_key(),
            params.output_params.verifying_key(),
        ));
    }
    if prover.requires_orchard_proof() || prover.requires_ironwood_proof() {
        let key =
            orchard::circuit::ProvingKey::build(orchard::circuit::OrchardCircuitVersion::PostNu6_3)
                .map_err(|e| anyhow!("proving key: {e:?}"))?;
        if prover.requires_orchard_proof() {
            prover = prover
                .create_orchard_proof(&key)
                .map_err(|e| anyhow!("Orchard proof: {e:?}"))?;
        }
        if prover.requires_ironwood_proof() {
            prover = prover
                .create_ironwood_proof(&key)
                .map_err(|e| anyhow!("Ironwood proof: {e:?}"))?;
        }
    }
    let proven = Redactor::new(prover.finish())
        .redact_sapling_with(|mut bundle| {
            bundle.redact_spends(|mut spend| spend.clear_proof_generation_key())
        })
        .finish();
    let finalized = SpendFinalizer::new(proven)
        .finalize_spends()
        .map_err(|e| anyhow!("spend finalizer: {e:?}"))?;
    let extractor = TransactionExtractor::new(finalized);
    let tx = match &sapling_vks {
        Some((spend_vk, output_vk)) => extractor.with_sapling(spend_vk, output_vk).extract(),
        None => extractor.extract(),
    }
    .map_err(|e| anyhow!("extract (verifies proofs, signatures, binding): {e:?}"))?;
    let effects = crate::fixture::effect_hash(&original_bytes)?;
    ensure!(*tx.txid().as_ref() == effects, "extracted txid != effects");
    let mut tx_bytes = Vec::new();
    tx.write(&mut tx_bytes)?;
    Ok(Nu8Signed {
        tx_bytes,
        signature_pools,
    })
}

/// Writes `<VAULT_NU8_EXPORT_DIR>/<name>.json` with the extracted transaction and
/// the backport's own txid and signature digests. A no-op when the variable is unset.
pub fn export_case(
    name: &str,
    network: NetworkId,
    original: &Pczt,
    signed: &Nu8Signed,
) -> Result<Option<PathBuf>> {
    let Some(dir) = std::env::var_os("VAULT_NU8_EXPORT_DIR") else {
        return Ok(None);
    };
    let dir = PathBuf::from(dir);
    std::fs::create_dir_all(&dir)?;
    let raw_branch = *original.global().consensus_branch_id();
    let branch = BranchId::try_from(raw_branch).map_err(|e| anyhow!("{e}"))?;
    let tx = Transaction::read(&signed.tx_bytes[..], branch)?;
    let signer = Signer::new(original.clone()).map_err(|e| anyhow!("{e:?}"))?;
    let inputs = original.transparent().inputs();
    let mut transparent_sighashes = Vec::new();
    for index in 0..inputs.len() {
        transparent_sighashes.push(hex::encode(
            signer
                .transparent_sighash(index)
                .map_err(|e| anyhow!("{e:?}"))?,
        ));
    }
    let prevouts: Vec<_> = inputs
        .iter()
        .map(|input| json!({"value": input.value(), "script_pubkey": hex::encode(input.script_pubkey())}))
        .collect();
    let original_bytes = original.clone().serialize().map_err(|e| anyhow!("{e:?}"))?;
    let value = json!({
        "name": name,
        "network": format!("{network:?}"),
        "synthetic_nu8_activation": u32::from(
            zcash_protocol::consensus::Parameters::activation_height(
                &synthetic_schedule(network),
                zcash_protocol::consensus::NetworkUpgrade::Nu8,
            )
            .unwrap(),
        ),
        "consensus_branch_id": raw_branch,
        "tx_version": original.global().tx_version(),
        "expiry_height": original.global().expiry_height(),
        "tx_hex": hex::encode(&signed.tx_bytes),
        "txid": hex::encode(tx.txid().as_ref()),
        "effect_hash": hex::encode(crate::fixture::effect_hash(&original_bytes)?),
        "shielded_sighash": hex::encode(signer.shielded_sighash()),
        "transparent_sighashes": transparent_sighashes,
        "prevouts": prevouts,
        "vault_signature_pools": signed.signature_pools.iter().map(|p| format!("{p:?}")).collect::<Vec<_>>(),
    });
    let path = dir.join(format!("{name}.json"));
    std::fs::write(&path, serde_json::to_vec_pretty(&value)?)?;
    Ok(Some(path))
}
