//! Online-only final transaction verification for native-producer captures.
//!
//! The offline signer never loads proving parameters or extracts transactions.
//! This module accepts a separately supplied proven copy of the retained PCZT,
//! proves that only proof fields were added, applies an already-bound response,
//! and asks the pinned PCZT extractor to verify every proof and signature.

use std::{
    collections::{BTreeMap, BTreeSet},
    fs::{File, Metadata, OpenOptions},
    io::Read,
    path::Path,
};

#[cfg(unix)]
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};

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
use seal_protocol::{ActionSignature, Message, PoolId};
use zcash_proofs::ZcashParameters;

use crate::{
    fixture::txid_from_io_finalized_pczt,
    native_producer_spend_fixture::{
        NativeProducerProfile, NativeProducerRequest, validate_fixture, verify_response,
    },
};

const SAPLING_SPEND_BYTES: usize = 47_958_396;
const SAPLING_OUTPUT_BYTES: usize = 3_592_860;
const MAX_PROVEN_ORIGINAL_BYTES: usize = 128 * 1024;
const VIZOR_OWNER_KEY: &str = "vizor:send-lock-owner-v1";
const SAPLING_SPEND_BLAKE2B: &str = "8270785a1a0d0bc77196f000ee6d221c9c9894f55307bd9357c3f0105d31ca63991ab91324160d8f53e2bbd3c2633a6eb8bdf5205d822e7f3f73edac51b2b70c";
const SAPLING_OUTPUT_BLAKE2B: &str = "657e3d38dbb5cb5e7dd2970e8b03d69b4787dd907285b5a7f0790dcc8072f60bf593b32cc2d1c030e00ff5ae64bf84c5c3beb84ddc841d48264b4a171744d028";

type SignatureLocation = (u8, usize);
type SignatureMap = BTreeMap<SignatureLocation, [u8; 64]>;

pub struct VerifiedSaplingParameters {
    parameters: ZcashParameters,
    pub spend_blake2b: &'static str,
    pub output_blake2b: &'static str,
}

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

/// Reads the two pinned public Sapling parameter files after exact size and
/// BLAKE2b-512 verification. The files are public proving material; this API
/// must never be pointed at wallet or application-secret storage.
pub fn load_verified_sapling_parameters(
    spend_path: &Path,
    output_path: &Path,
) -> Result<VerifiedSaplingParameters> {
    let spend = read_parameter(
        spend_path,
        SAPLING_SPEND_BYTES,
        SAPLING_SPEND_BLAKE2B,
        "Sapling spend",
    )?;
    let output = read_parameter(
        output_path,
        SAPLING_OUTPUT_BYTES,
        SAPLING_OUTPUT_BLAKE2B,
        "Sapling output",
    )?;
    // parse_parameters repeats the pinned hash validation. Pre-validation above
    // makes its historical panic-on-invalid-input contract unreachable without
    // a collision or an implementation defect.
    let parameters = zcash_proofs::parse_parameters(&spend[..], &output[..], None::<&[u8]>);
    Ok(VerifiedSaplingParameters {
        parameters,
        spend_blake2b: SAPLING_SPEND_BLAKE2B,
        output_blake2b: SAPLING_OUTPUT_BLAKE2B,
    })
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
    sapling_parameters: &VerifiedSaplingParameters,
) -> Result<FinalizedNativeProducerTransaction> {
    let authorization = verify_response(profile, response_bytes)?;
    let signatures = response_signatures(profile, response_bytes)?;
    let finalized = verify_and_finalize_bound_proven_original(
        profile.original_pczt(),
        proven_original,
        &signatures,
        authorization.effect_hash,
        sapling_parameters,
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
    sapling_parameters: &VerifiedSaplingParameters,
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
    let spend_vk = sapling_parameters.parameters.spend_params.verifying_key();
    let output_vk = sapling_parameters.parameters.output_params.verifying_key();
    let transaction = TransactionExtractor::new(finalized)
        .with_sapling(&spend_vk, &output_vk)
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
/// under the canonical Sapling verifying keys, so neither matching effects nor
/// matching spend-authorization locations can stand in for proof validation.
pub fn verify_bound_signed_proven(
    retained_signed: &[u8],
    signed_proven: &[u8],
    expected_effect_hash: [u8; 32],
    sapling_parameters: &VerifiedSaplingParameters,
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
    let spend_vk = sapling_parameters.parameters.spend_params.verifying_key();
    let output_vk = sapling_parameters.parameters.output_params.verifying_key();
    let transaction = TransactionExtractor::new(finalized)
        .with_sapling(&spend_vk, &output_vk)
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

fn read_parameter(
    path: &Path,
    expected_len: usize,
    expected_hash: &str,
    label: &str,
) -> Result<Vec<u8>> {
    let (mut file, metadata) = open_parameter(path, label)?;
    ensure!(
        metadata.len() == expected_len as u64,
        "{label} parameter length differs"
    );
    let mut bytes = Vec::with_capacity(expected_len + 1);
    file.by_ref()
        .take(expected_len as u64 + 1)
        .read_to_end(&mut bytes)?;
    ensure!(
        bytes.len() == expected_len,
        "{label} parameter length changed while reading"
    );
    ensure!(
        blake2b_simd::blake2b(&bytes).to_hex().as_str() == expected_hash,
        "{label} parameter BLAKE2b-512 differs"
    );
    Ok(bytes)
}

#[cfg(unix)]
fn open_parameter(path: &Path, label: &str) -> Result<(File, Metadata)> {
    let before = std::fs::symlink_metadata(path)
        .with_context(|| format!("read {label} parameter metadata at {}", path.display()))?;
    ensure!(
        !before.file_type().is_symlink(),
        "{label} parameter path is a symlink"
    );
    ensure!(
        before.file_type().is_file(),
        "{label} parameter is not a regular file"
    );
    let file = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(path)
        .with_context(|| format!("open {}", path.display()))?;
    let opened = file
        .metadata()
        .with_context(|| format!("read opened {label} parameter metadata"))?;
    ensure!(
        opened.file_type().is_file(),
        "opened {label} parameter is not a regular file"
    );
    ensure_same_file(&before, &opened, label)?;
    let after = std::fs::symlink_metadata(path)
        .with_context(|| format!("recheck {label} parameter path at {}", path.display()))?;
    ensure!(
        !after.file_type().is_symlink(),
        "{label} parameter path became a symlink"
    );
    ensure_same_file(&after, &opened, label)?;
    Ok((file, opened))
}

#[cfg(unix)]
fn ensure_same_file(path_metadata: &Metadata, opened: &Metadata, label: &str) -> Result<()> {
    ensure!(
        path_metadata.dev() == opened.dev() && path_metadata.ino() == opened.ino(),
        "{label} parameter path changed while opening"
    );
    Ok(())
}

#[cfg(not(unix))]
fn open_parameter(_path: &Path, _label: &str) -> Result<(File, Metadata)> {
    anyhow::bail!("verified Sapling parameter loading is unsupported on this host")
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
        .redact_sapling_with(|mut bundle| {
            bundle.redact_spends(|mut spends| spends.clear_zkproof());
            bundle.redact_outputs(|mut outputs| outputs.clear_zkproof());
        })
        .redact_orchard_with(|mut bundle| bundle.clear_zkproof())
        .redact_ironwood_with(|mut bundle| bundle.clear_zkproof())
        .finish()
        .serialize()
        .map_err(|error| anyhow::anyhow!("serialize proofless PCZT: {error:?}"))
}

fn ensure_required_proofs(pczt: &Pczt) -> Result<()> {
    let prover = Prover::new(pczt.clone());
    ensure!(
        !prover.requires_sapling_proofs(),
        "proven original is missing a Sapling proof"
    );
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
    match (&fixture.request, Message::decode(bytes)?) {
        (NativeProducerRequest::Legacy(_), Message::SigningResponse(response)) => {
            Ok(response.signatures)
        }
        (NativeProducerRequest::Context(_), Message::ContextSigningResponse(response)) => {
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
    use seal_core::spend_v2::{sign_context_spend_v2, sign_spend_v2};

    #[cfg(unix)]
    use std::{ffi::CString, os::unix::ffi::OsStrExt};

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
            NativeProducerRequest::Context(_) => Message::ContextSigningResponse(
                sign_context_spend_v2(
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

    #[cfg(unix)]
    #[test]
    fn parameter_open_rejects_symlinks_special_files_and_wrong_descriptor_identity() {
        let temp = tempfile::tempdir().unwrap();
        let regular = temp.path().join("regular");
        let other = temp.path().join("other");
        std::fs::write(&regular, b"regular").unwrap();
        std::fs::write(&other, b"other").unwrap();

        let symlink = temp.path().join("symlink");
        std::os::unix::fs::symlink(&regular, &symlink).unwrap();
        let error = open_parameter(&symlink, "test").unwrap_err();
        assert!(error.to_string().contains("symlink"));

        let fifo = temp.path().join("fifo");
        let fifo_path = CString::new(fifo.as_os_str().as_bytes()).unwrap();
        // SAFETY: the CString is NUL-terminated and lives through this call.
        assert_eq!(unsafe { libc::mkfifo(fifo_path.as_ptr(), 0o600) }, 0);
        let error = open_parameter(&fifo, "test").unwrap_err();
        assert!(error.to_string().contains("not a regular file"));

        let regular_metadata = std::fs::metadata(&regular).unwrap();
        let other_file = File::open(&other).unwrap();
        let other_metadata = other_file.metadata().unwrap();
        let error = ensure_same_file(&regular_metadata, &other_metadata, "test").unwrap_err();
        assert!(error.to_string().contains("changed while opening"));
    }

    #[test]
    #[ignore = "requires canonical public Sapling parameters via SEAL_SAPLING_PARAMS_DIR"]
    fn canonical_parameters_load_and_mutated_or_swapped_files_fail() {
        let directory = std::env::var_os("SEAL_SAPLING_PARAMS_DIR").unwrap();
        let directory = Path::new(&directory);
        let spend = directory.join("sapling-spend.params");
        let output = directory.join("sapling-output.params");
        let parameters = load_verified_sapling_parameters(&spend, &output).unwrap();
        let profile = NativeProducerProfile::V5OwnedInternalSapling;
        let error = verify_and_finalize_native_producer(
            profile,
            &signed(profile),
            profile.original_pczt(),
            &parameters,
        )
        .unwrap_err();
        assert!(
            error.to_string().contains("missing a Sapling proof"),
            "unexpected unproven rejection: {error:#}"
        );
        assert!(load_verified_sapling_parameters(&output, &spend).is_err());

        let temp = tempfile::tempdir().unwrap();
        let mutated = temp.path().join("sapling-spend.params");
        let mut bytes = std::fs::read(&spend).unwrap();
        let middle = bytes.len() / 2;
        bytes[middle] ^= 1;
        std::fs::write(&mutated, bytes).unwrap();
        assert!(load_verified_sapling_parameters(&mutated, &output).is_err());
        assert!(load_verified_sapling_parameters(&temp.path().join("missing"), &output).is_err());
    }
}
