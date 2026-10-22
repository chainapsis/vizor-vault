//! Public-SDK Sapling-spend fixtures for negative signer admission tests.
//!
//! The fixture is built through the pinned transaction builder and a real
//! Sapling note/Merkle witness. It deliberately stops before proofs or
//! signatures because every Vault profile must reject the non-empty Sapling
//! bundle during keyless admission.

use anyhow::{Context, Result, ensure};
use incrementalmerkletree::Retention;
use orchard::keys::{FullViewingKey as OrchardFullViewingKey, Scope, SpendingKey};
use pczt::{
    Pczt,
    roles::{creator::Creator, io_finalizer::IoFinalizer},
};
use rand::{SeedableRng, rngs::StdRng};
use sapling::{
    Anchor, Node,
    builder::{Builder as SaplingBuilder, BundleType},
    note_encryption::{SaplingDomain, Zip212Enforcement},
    prover::mock::{MockOutputProver, MockSpendProver},
    value::NoteValue,
    zip32::ExtendedSpendingKey,
};
use sha2::{Digest, Sha256};
use shardtree::{ShardTree, store::memory::MemoryShardStore};
use zcash_client_backend::fees::StandardFeeRule;
use zcash_note_encryption::try_note_decryption;
use zcash_primitives::transaction::builder::{BuildConfig, Builder, BundlePadding, PcztResult};
use zcash_protocol::{
    consensus::{Network, NetworkConstants, Parameters},
    memo::{Memo, MemoBytes},
    value::Zatoshis,
};

const NONZERO_NOTE_VALUE: u64 = 1_000_000;
// One Sapling spend and one Ironwood output each contribute a padded two-action
// bundle under ZIP 317, for four logical actions total.
const ZIP317_FEE: u64 = 20_000;
const SAPLING_SEED: [u8; 32] = [0x73; 32];
const ORCHARD_SEED: [u8; 32] = [0x6f; 32];
const RNG_SEED: [u8; 32] = [0x52; 32];

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SaplingSpendFixture {
    /// Canonical I/O-finalized PCZT produced by the pinned public builder.
    pub original_pczt: Vec<u8>,
    pub sha256: [u8; 32],
    pub spend_value_zat: u64,
    pub sapling_spends: usize,
    pub sapling_outputs: usize,
}

/// Builds a real non-zero Sapling spend with a supported Ironwood output.
pub fn build_nonzero_sapling_spend() -> Result<SaplingSpendFixture> {
    build_sapling_spend(NONZERO_NOTE_VALUE, true)
}

/// Experiments with a zero-valued Sapling spend using only public builder APIs.
///
/// A successful result is evidence that the pinned builder retained the spend;
/// an error must be reported as an unavailable producer shape, not replaced by
/// direct PCZT-field or raw-CBOR fabrication.
pub fn try_build_zero_sapling_spend() -> Result<SaplingSpendFixture> {
    build_sapling_spend(0, false)
}

fn build_sapling_spend(
    spend_value_zat: u64,
    include_balancing_orchard_output: bool,
) -> Result<SaplingSpendFixture> {
    let target_height =
        crate::fixture::synthetic_nu6_3_target_height(vault_protocol::NetworkId::Testnet)?;
    let mut rng = StdRng::from_seed(RNG_SEED);
    let sapling_extsk = ExtendedSpendingKey::master(&SAPLING_SEED);
    let sapling_dfvk = sapling_extsk.to_diversifiable_full_viewing_key();
    let sapling_recipient = sapling_dfvk.default_address().1;
    let note_value = NoteValue::from_raw(spend_value_zat);

    // Produce and decrypt the note through the public Sapling builder. The
    // mock prover changes proof bytes only; note encryption and recovery are
    // the same pinned library implementation used by the production builder.
    let note = {
        let mut builder = SaplingBuilder::new(
            Zip212Enforcement::On,
            BundleType::DEFAULT,
            Anchor::empty_tree(),
        );
        builder
            .add_output(
                None,
                sapling_recipient,
                note_value,
                Memo::Empty.encode().into_bytes(),
            )
            .context("add synthetic Sapling note output")?;
        let (bundle, metadata) = builder
            .build::<MockSpendProver, MockOutputProver, _, i64>(&[], &mut rng)
            .context("build synthetic Sapling note")?
            .context("Sapling note builder returned no bundle")?;
        let output = bundle
            .shielded_outputs()
            .get(
                metadata
                    .output_index(0)
                    .context("Sapling note output index")?,
            )
            .context("Sapling note output")?;
        let domain = SaplingDomain::new(Zip212Enforcement::On);
        let (note, _, _) =
            try_note_decryption(&domain, &sapling_dfvk.to_external_ivk().prepare(), output)
                .context("decrypt synthetic Sapling note")?;
        note
    };

    let (anchor, merkle_path) = {
        let leaf = Node::from_cmu(&note.cmu());
        let mut tree = ShardTree::<_, 32, 16>::new(MemoryShardStore::<Node, u32>::empty(), 100);
        tree.append(leaf, Retention::Marked)
            .context("append Sapling note commitment")?;
        tree.checkpoint(target_height - 1)
            .context("checkpoint Sapling note tree")?;
        let path = tree
            .witness_at_checkpoint_depth(0.into(), 0)
            .context("read Sapling witness")?
            .context("missing Sapling witness")?;
        (path.root(leaf).into(), path)
    };

    let network = Network::TestNetwork;
    let mut builder = Builder::new(
        network,
        target_height.into(),
        BuildConfig::Standard {
            sapling_anchor: Some(anchor),
            orchard_anchor: None,
            ironwood_anchor: Some(orchard::Anchor::empty_tree()),
            orchard_padding: BundlePadding::DEFAULT,
            ironwood_padding: BundlePadding::DEFAULT,
        },
    );
    builder
        .add_sapling_spend::<StandardFeeRule>(sapling_dfvk.fvk().clone(), note, merkle_path)
        .map_err(|error| anyhow::anyhow!("add real Sapling spend: {error:?}"))?;
    if include_balancing_orchard_output {
        let orchard_sk = SpendingKey::from_zip32_seed(
            &ORCHARD_SEED,
            network.network_type().coin_type(),
            zip32::AccountId::ZERO,
        )
        .map_err(|_| anyhow::anyhow!("derive synthetic Orchard key"))?;
        let orchard_fvk = OrchardFullViewingKey::from(&orchard_sk);
        builder
            .add_ironwood_output::<StandardFeeRule>(
                None,
                orchard_fvk.address_at(0u32, Scope::External),
                Zatoshis::from_u64(spend_value_zat - ZIP317_FEE)
                    .map_err(|_| anyhow::anyhow!("synthetic Orchard value"))?,
                MemoBytes::empty(),
            )
            .map_err(|error| anyhow::anyhow!("add balancing Ironwood output: {error:?}"))?;
    }
    let PcztResult { pczt_parts, .. } = builder
        .build_for_pczt(&mut rng, &StandardFeeRule::Zip317)
        .context("build Sapling-spend PCZT")?;
    let pczt = Creator::build_from_parts(pczt_parts).context("create Sapling-spend PCZT")?;
    let pczt = IoFinalizer::new(pczt)
        .finalize_io()
        .map_err(|error| anyhow::anyhow!("finalize Sapling-spend PCZT I/O: {error:?}"))?;
    let original_pczt = pczt
        .serialize()
        .map_err(|error| anyhow::anyhow!("serialize Sapling-spend PCZT: {error:?}"))?;
    let reparsed = Pczt::parse(&original_pczt)
        .map_err(|error| anyhow::anyhow!("parse Sapling-spend PCZT: {error:?}"))?;
    ensure!(
        reparsed.clone().serialize().ok().as_deref() == Some(original_pczt.as_slice()),
        "Sapling-spend PCZT is not canonical"
    );
    ensure!(
        reparsed.sapling().spends().len() == 1,
        "public builder did not retain exactly one Sapling spend"
    );
    let sha256 = Sha256::digest(&original_pczt).into();
    Ok(SaplingSpendFixture {
        original_pczt,
        sha256,
        spend_value_zat,
        sapling_spends: reparsed.sapling().spends().len(),
        sapling_outputs: reparsed.sapling().outputs().len(),
    })
}

#[cfg(test)]
mod tests {
    use std::{env, fs, path::PathBuf};

    use super::*;
    use serde_json::json;
    use vault_core::{
        AccountContext, Error as OrdinaryError, Policy,
        independent_batch::{
            IndependentBatchError, IndependentBatchPolicy, validate_independent_batch_request,
        },
        independent_spend_bundle::{
            IndependentSpendBundleError, validate_independent_spend_bundle,
        },
        linked_tex::{LinkedTexError, preflight_linked_tex_request},
        multiple_recipient::{
            MultipleRecipientPolicy, validate_multiple_recipient_signing_request,
        },
        native_vault::{VaultDraft, VaultMaterial, VaultProcessViewingIdentity},
        spend_v2::{SpendError, SpendPolicyV2, preflight_spend_v2},
        transparent_operation::{
            OperationError, preflight_transparent_operation, validate_transparent_operation,
        },
        validate_signing_request,
    };
    use vault_protocol::{
        BatchId, EffectHash, IndependentBatchRequest, IndependentBatchRequestItem, NetworkId,
        RequestId, ReviewHash, SigningRequest,
        independent_spend_bundle::{
            IndependentSpendBundleId, IndependentSpendBundleRequest,
            IndependentSpendBundleRequestItem, IndependentSpendRequest,
        },
        transparent_operation::{OperationTransaction, TransparentOperationRequest},
    };

    fn vault_material() -> VaultMaterial {
        let mut words = [0_u16; 24];
        words[23] = 102;
        let draft = VaultDraft::restore_for_network(&words, NetworkId::Testnet).unwrap();
        let answers = draft
            .confirmation_positions()
            .iter()
            .map(|position| words[*position as usize])
            .collect::<Vec<_>>();
        draft.confirm(&answers).unwrap()
    }

    fn identity() -> VaultProcessViewingIdentity {
        vault_material().into_process_viewing_identity().unwrap()
    }

    fn request(id: u8, pczt: &[u8], account: &AccountContext) -> SigningRequest {
        SigningRequest::new(
            RequestId([id; 32]),
            NetworkId::Testnet,
            account.account_commitment(),
            pczt.to_vec(),
        )
        .unwrap()
    }

    #[test]
    fn public_builder_retains_a_canonical_nonzero_sapling_spend() {
        let fixture = build_nonzero_sapling_spend().unwrap();
        assert_eq!(fixture.spend_value_zat, NONZERO_NOTE_VALUE);
        assert_eq!(fixture.sapling_spends, 1);
        assert_ne!(fixture.sha256, [0; 32]);
    }

    #[test]
    fn frozen_nonzero_fixture_is_canonical_and_manifested_without_zero_coverage() {
        let bytes =
            include_bytes!("../../../fixtures/sapling-rejection/nonzero-sapling-spend.pczt");
        assert_eq!(bytes.len(), 7_774);
        assert_eq!(
            hex::encode(Sha256::digest(bytes)),
            "b0ac66a6ca1ca510ea01f1dfd970aa7b14bebbc33272055369d1103a8f3794ba"
        );
        let parsed = Pczt::parse(bytes).unwrap();
        assert_eq!(parsed.sapling().spends().len(), 1);
        assert_eq!(parsed.sapling().outputs().len(), 2);
        assert_eq!(parsed.serialize().unwrap().as_slice(), bytes);

        let manifest: serde_json::Value = serde_json::from_slice(include_bytes!(
            "../../../fixtures/sapling-rejection/manifest.json"
        ))
        .unwrap();
        assert_eq!(manifest["nonzero"]["bytes"], 7_774);
        assert_eq!(manifest["nonzero"]["sapling_spends"], 1);
        assert_eq!(manifest["nonzero"]["sapling_outputs"], 2);
        assert_eq!(manifest["zero_experiment"]["status"], "unavailable");
        assert_eq!(manifest["zero_experiment"]["coverage"], "none");
    }

    #[test]
    fn write_fixture_packet_when_requested() {
        let Some(destination) = env::var_os("VAULT_SAPLING_REJECTION_FIXTURE_DIR") else {
            return;
        };
        let destination = PathBuf::from(destination);
        assert!(
            !destination.exists(),
            "Sapling rejection fixture destination already exists"
        );
        fs::create_dir_all(&destination).unwrap();

        let nonzero = build_nonzero_sapling_spend().unwrap();
        fs::write(
            destination.join("nonzero-sapling-spend.pczt"),
            &nonzero.original_pczt,
        )
        .unwrap();
        let zero = match try_build_zero_sapling_spend() {
            Ok(value) => {
                fs::write(
                    destination.join("zero-sapling-spend.pczt"),
                    &value.original_pczt,
                )
                .unwrap();
                json!({
                    "status": "retained",
                    "file": "zero-sapling-spend.pczt",
                    "bytes": value.original_pczt.len(),
                    "sha256": hex::encode(value.sha256),
                    "spend_value_zat": value.spend_value_zat,
                    "sapling_spends": value.sapling_spends,
                    "sapling_outputs": value.sapling_outputs,
                })
            }
            Err(error) => json!({
                "status": "unavailable",
                "reason": format!("{error:#}"),
                "coverage": "none",
            }),
        };
        let manifest = json!({
            "schema": "seal-sapling-rejection-fixture-v1",
            "synthetic_only": true,
            "network": "testnet",
            "source": "pinned public transaction and Sapling builders",
            "note_funding": "Sapling builder with deterministic public entropy and mock proof bytes",
            "proof_verification": "not performed or claimed; signer rejection precedes proof and signature work",
            "nonzero": {
                "file": "nonzero-sapling-spend.pczt",
                "bytes": nonzero.original_pczt.len(),
                "sha256": hex::encode(nonzero.sha256),
                "spend_value_zat": nonzero.spend_value_zat,
                "sapling_spends": nonzero.sapling_spends,
                "sapling_outputs": nonzero.sapling_outputs,
            },
            "zero_experiment": zero,
        });
        fs::write(
            destination.join("manifest.json"),
            serde_json::to_vec_pretty(&manifest).unwrap(),
        )
        .unwrap();
    }

    #[test]
    fn zero_sapling_spend_experiment_never_fabricates_pczt_fields() {
        match try_build_zero_sapling_spend() {
            Ok(fixture) => {
                assert_eq!(fixture.spend_value_zat, 0);
                assert_eq!(fixture.sapling_spends, 1);
            }
            Err(error) => {
                assert!(
                    !error.to_string().is_empty(),
                    "zero-spend experiment must retain the public builder error"
                );
            }
        }
    }

    #[test]
    fn ordinary_and_multiple_recipient_reject_real_sapling_spend() {
        let fixture = build_nonzero_sapling_spend().unwrap();
        let identity = identity();
        let paired = identity.paired_account();
        let request = request(0x21, &fixture.original_pczt, paired);
        assert!(matches!(
            validate_signing_request(Policy::nu6_3(NetworkId::Testnet), &request, paired),
            Err(OrdinaryError::UnsupportedSapling)
        ));
        assert!(matches!(
            preflight_spend_v2(
                SpendPolicyV2::provisional(NetworkId::Testnet),
                request.clone()
            ),
            Err(SpendError::UnsupportedSapling)
        ));
        assert!(matches!(
            validate_multiple_recipient_signing_request(
                MultipleRecipientPolicy::bounded(NetworkId::Testnet),
                &request,
                paired,
            ),
            Err(OrdinaryError::UnsupportedSapling)
        ));
    }

    #[test]
    fn independent_wrappers_preserve_real_sapling_member_location() {
        let fixture = build_nonzero_sapling_spend().unwrap();
        let identity = identity();
        let paired = identity.paired_account();
        let first = request(0x31, &fixture.original_pczt, paired);
        let supported = crate::fixture::build_vault_fixture().unwrap();
        let second = request(0x32, &supported.signer_pczt, paired);
        let batch = IndependentBatchRequest::new(
            BatchId::new([0x33; 32]),
            NetworkId::Testnet,
            paired.account_commitment(),
            vec![
                IndependentBatchRequestItem::new(
                    0,
                    first.request_id,
                    first.network,
                    first.account_commitment,
                    first.pczt().to_vec(),
                    ReviewHash::new([1; 32]),
                    EffectHash::new([2; 32]),
                    1,
                    0,
                    1,
                )
                .unwrap(),
                IndependentBatchRequestItem::new(
                    1,
                    second.request_id,
                    second.network,
                    second.account_commitment,
                    second.pczt().to_vec(),
                    ReviewHash::new([3; 32]),
                    EffectHash::new([4; 32]),
                    1,
                    0,
                    1,
                )
                .unwrap(),
            ],
        )
        .unwrap();
        assert!(matches!(
            validate_independent_batch_request(
                IndependentBatchPolicy::bounded(NetworkId::Testnet),
                &batch,
                paired,
            ),
            Err(IndependentBatchError::Ordinary {
                index: 0,
                source: OrdinaryError::UnsupportedSapling,
            })
        ));

        let bundle = IndependentSpendBundleRequest::new(
            IndependentSpendBundleId([0x34; 32]),
            NetworkId::Testnet,
            paired.account_commitment(),
            vec![
                IndependentSpendBundleRequestItem {
                    ordinal: 0,
                    request: IndependentSpendRequest::Signing(first),
                },
                IndependentSpendBundleRequestItem {
                    ordinal: 1,
                    request: IndependentSpendRequest::Signing(second),
                },
            ],
        )
        .unwrap();
        assert!(matches!(
            validate_independent_spend_bundle(
                &bundle,
                identity.legacy_account(),
                identity.paired_account(),
            ),
            Err(IndependentSpendBundleError::Member {
                ordinal: 0,
                source: SpendError::UnsupportedSapling,
            })
        ));
    }

    #[test]
    fn transparent_operation_rejects_real_sapling_spend_before_context() {
        let fixture = build_nonzero_sapling_spend().unwrap();
        let identity = identity();
        let context = identity.transparent_operation();
        let paired = context.paired_account();
        let request = TransparentOperationRequest::new(
            RequestId([0x41; 32]),
            NetworkId::Testnet,
            paired.base_account.account_commitment,
            paired.operation_context_commitment().unwrap(),
            vec![OperationTransaction::new(RequestId([0x43; 32]), fixture.original_pczt).unwrap()],
            None,
            None,
        )
        .unwrap();
        assert!(matches!(
            preflight_transparent_operation(
                SpendPolicyV2::provisional(NetworkId::Testnet),
                request.clone(),
            ),
            Err(OperationError::Validation(SpendError::UnsupportedSapling))
        ));
        assert!(matches!(
            validate_transparent_operation(
                SpendPolicyV2::provisional(NetworkId::Testnet),
                &request,
                context,
            ),
            Err(OperationError::Validation(SpendError::UnsupportedSapling))
        ));
    }

    #[test]
    fn linked_tex_rejects_real_sapling_funding_before_topology() {
        let fixture = build_nonzero_sapling_spend().unwrap();
        let existing =
            crate::linked_tex_fixture::build_linked_tex_request_for_network(NetworkId::Testnet)
                .unwrap();
        let old = existing.request;
        let funding = vault_protocol::LinkedTexFundingRequest::new(
            old.funding.request_id,
            old.network,
            old.account_commitment,
            fixture.original_pczt,
            old.funding.review_hash,
            old.funding.effect_hash,
            old.funding.ephemeral_index,
            old.funding.ephemeral_pubkey,
            old.funding.ephemeral_output_index,
            old.funding.ephemeral_value_zat,
            old.funding.fee_zat,
            old.funding.shielded_change_zat,
        )
        .unwrap();
        let request = vault_protocol::LinkedTexRequest::new(
            old.request_id,
            old.network,
            old.account_commitment,
            old.tex_context_commitment,
            old.expiry_height,
            old.original_tex_address,
            old.recipient_p2pkh_hash,
            funding,
            old.payment,
        )
        .unwrap();
        assert!(matches!(
            preflight_linked_tex_request(Policy::nu6_3(NetworkId::Testnet), request),
            Err(LinkedTexError::Pczt(OrdinaryError::UnsupportedSapling))
        ));
    }
}
