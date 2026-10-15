//! A synthetic Orchard and Ironwood transaction built with the pinned upstream APIs.

use std::sync::OnceLock;

use anyhow::{Context, Result, ensure};
use incrementalmerkletree::Retention;
use orchard::{
    keys::{FullViewingKey, Scope, SpendingKey},
    note::{NoteVersion, RandomSeed, Rho},
    tree::MerkleHashOrchard,
};
use pczt::{
    Pczt,
    roles::{creator::Creator, io_finalizer::IoFinalizer, prover::Prover, updater::Updater},
};
use rand::{SeedableRng, rngs::StdRng};
use shardtree::{ShardTree, store::memory::MemoryShardStore};
use zcash_primitives::transaction::{
    builder::{BuildConfig, Builder, BundlePadding},
    fees::zip317,
};
use zcash_protocol::{
    consensus::{NetworkConstants, Parameters, TEST_NETWORK},
    memo::MemoBytes,
    value::Zatoshis,
};

use crate::fixture::{
    ActionLocation, Pool, SYNTHETIC_RECIPIENT_SEED, SYNTHETIC_SENDER_SEED, TARGET_HEIGHT,
    txid_from_io_finalized_pczt,
};

pub const ORCHARD_INPUT_ZAT: u64 = 600_000;
pub const IRONWOOD_INPUT_ZAT: u64 = 400_000;
pub const RECIPIENT_ZAT: u64 = 200_000;
pub const FEE_ZAT: u64 = 20_000;
pub const CHANGE_ZAT: u64 = 780_000;

#[derive(Clone, Debug)]
pub struct MixedPoolFixture {
    pub base_pczt: Vec<u8>,
    pub signer_pczt: Vec<u8>,
    pub account_ufvk: String,
    pub required_signatures: Vec<ActionLocation>,
    pub effect_hash: [u8; 32],
}

fn note_and_path(
    fvk: &FullViewingKey,
    version: NoteVersion,
    value: u64,
    nonce: u8,
) -> Result<(orchard::Note, orchard::Anchor, orchard::tree::MerklePath)> {
    let rho = Rho::from_bytes(&[nonce; 32])
        .into_option()
        .context("canonical synthetic rho")?;
    let rseed = (0..=u8::MAX)
        .find_map(|byte| RandomSeed::from_bytes([byte; 32], &rho).into_option())
        .context("valid synthetic note randomness")?;
    let note = orchard::Note::from_parts(
        fvk.address_at(u32::from(nonce), Scope::External),
        orchard::value::NoteValue::from_raw(value),
        rho,
        rseed,
        version,
    )
    .into_option()
    .context("valid synthetic note")?;
    let leaf = MerkleHashOrchard::from_cmx(&note.commitment().into());
    let mut tree =
        ShardTree::<_, 32, 16>::new(MemoryShardStore::<MerkleHashOrchard, u32>::empty(), 100);
    tree.append(leaf, Retention::Marked)?;
    tree.checkpoint(TARGET_HEIGHT - 1)?;
    let path = tree
        .witness_at_checkpoint_depth(0.into(), 0)?
        .context("synthetic note witness")?;
    Ok((note, path.root(leaf).into(), path.into()))
}

/// Builds an actual mixed-pool transaction, not a duplicated serialized bundle.
pub fn build_mixed_pool_fixture() -> Result<MixedPoolFixture> {
    build_fixture_variant(&SYNTHETIC_SENDER_SEED, None)
}

/// Builds the same bounded profile for a caller's public synthetic seed.
pub fn build_mixed_pool_fixture_for_seed(seed: &[u8]) -> Result<MixedPoolFixture> {
    build_fixture_variant(seed, None)
}

/// The PCZT claims the local account but spends another account's Orchard note.
pub fn build_foreign_orchard_input_fixture() -> Result<MixedPoolFixture> {
    build_fixture_variant(&SYNTHETIC_SENDER_SEED, Some(Pool::Orchard))
}

/// The PCZT claims the local account but spends another account's Ironwood note.
pub fn build_foreign_ironwood_input_fixture() -> Result<MixedPoolFixture> {
    build_fixture_variant(&SYNTHETIC_SENDER_SEED, Some(Pool::Ironwood))
}

fn build_fixture_variant(
    seed: &[u8],
    foreign_input_pool: Option<Pool>,
) -> Result<MixedPoolFixture> {
    let params = TEST_NETWORK;
    let account = zip32::AccountId::ZERO;
    let coin_type = params.network_type().coin_type();
    let sender_key = SpendingKey::from_zip32_seed(seed, coin_type, account)
        .map_err(|_| anyhow::anyhow!("derive synthetic sender"))?;
    let fvk = FullViewingKey::from(&sender_key);
    let account_ufvk = {
        use zcash_address::unified::{Encoding, Fvk, Ufvk};
        Ufvk::try_from_items(vec![Fvk::Orchard(fvk.to_bytes())])?.encode(&params.network_type())
    };
    let recipient_key = SpendingKey::from_zip32_seed(&SYNTHETIC_RECIPIENT_SEED, coin_type, account)
        .map_err(|_| anyhow::anyhow!("derive synthetic recipient"))?;
    let recipient_fvk = FullViewingKey::from(&recipient_key);
    let recipient = recipient_fvk.address_at(7u32, Scope::External);
    let recipient_address =
        zcash_keys::address::UnifiedAddress::from_receivers(Some(recipient), None, None)
            .context("recipient Unified Address")?
            .encode(&params);
    let orchard_fvk = if foreign_input_pool == Some(Pool::Orchard) {
        &recipient_fvk
    } else {
        &fvk
    };
    let ironwood_fvk = if foreign_input_pool == Some(Pool::Ironwood) {
        &recipient_fvk
    } else {
        &fvk
    };
    let (orchard_note, orchard_anchor, orchard_path) =
        note_and_path(orchard_fvk, NoteVersion::V2, ORCHARD_INPUT_ZAT, 1)?;
    let (ironwood_note, ironwood_anchor, ironwood_path) =
        note_and_path(ironwood_fvk, NoteVersion::V3, IRONWOOD_INPUT_ZAT, 2)?;
    let mut builder = Builder::new(
        params,
        TARGET_HEIGHT.into(),
        BuildConfig::Standard {
            sapling_anchor: None,
            orchard_anchor: Some(orchard_anchor),
            ironwood_anchor: Some(ironwood_anchor),
            orchard_padding: BundlePadding::DEFAULT,
            ironwood_padding: BundlePadding::DEFAULT,
        },
    );
    builder
        .add_orchard_spend::<zip317::FeeError>(orchard_fvk.clone(), orchard_note, orchard_path)
        .map_err(|error| anyhow::anyhow!("add Orchard input: {error:?}"))?;
    builder
        .add_ironwood_spend::<zip317::FeeError>(ironwood_fvk.clone(), ironwood_note, ironwood_path)
        .map_err(|error| anyhow::anyhow!("add Ironwood input: {error:?}"))?;
    builder
        .add_ironwood_output::<zip317::FeeError>(
            Some(fvk.to_ovk(Scope::External)),
            recipient,
            Zatoshis::const_from_u64(RECIPIENT_ZAT),
            MemoBytes::from_bytes(b"Synthetic mixed-pool payment")?,
        )
        .map_err(|error| anyhow::anyhow!("add external output: {error:?}"))?;
    builder
        .add_ironwood_output::<zip317::FeeError>(
            Some(fvk.to_ovk(Scope::Internal)),
            fvk.address_at(1u32, Scope::Internal),
            Zatoshis::const_from_u64(CHANGE_ZAT),
            MemoBytes::empty(),
        )
        .map_err(|error| anyhow::anyhow!("add owned change: {error:?}"))?;
    let built = builder
        .build_for_pczt(StdRng::from_seed([0x71; 32]), &zip317::FeeRule::standard())
        .map_err(|error| anyhow::anyhow!("build mixed-pool PCZT: {error:?}"))?;
    let required_signatures = vec![
        ActionLocation {
            pool: Pool::Orchard,
            action_index: built
                .orchard_meta
                .spend_action_index(0)
                .context("Orchard input index")? as u32,
        },
        ActionLocation {
            pool: Pool::Ironwood,
            action_index: built
                .ironwood_meta
                .spend_action_index(0)
                .context("Ironwood input index")? as u32,
        },
    ];
    let recipient_index = built
        .ironwood_meta
        .output_action_index(0)
        .context("recipient output index")?;
    let created = Creator::build_from_parts(built.pczt_parts).context("create mixed PCZT")?;
    let finalized = IoFinalizer::new(created)
        .finalize_io()
        .map_err(|error| anyhow::anyhow!("finalize mixed inputs/outputs: {error:?}"))?;
    let pczt = Updater::new(finalized)
        .update_ironwood_with(|mut bundle| {
            bundle.update_action_with(recipient_index, |mut action| {
                action.set_output_user_address(recipient_address);
                Ok(())
            })
        })
        .map_err(|error| anyhow::anyhow!("attach verified recipient address: {error:?}"))?
        .finish();
    ensure!(pczt.orchard().actions().len() == 2 && pczt.ironwood().actions().len() == 2);
    ensure!(*pczt.orchard().value_sum() == (ORCHARD_INPUT_ZAT, false));
    ensure!(*pczt.ironwood().value_sum() == (ORCHARD_INPUT_ZAT - FEE_ZAT, true));
    let signer_pczt = zcash_client_backend::data_api::wallet::redact_pczt_for_signer(
        &pczt,
        zcash_client_backend::data_api::wallet::SignerView::Compact,
    )
    .serialize()
    .map_err(|error| anyhow::anyhow!("serialize mixed signer view: {error:?}"))?;
    let effect_hash = *txid_from_io_finalized_pczt(pczt.clone())?.as_ref();
    let base_pczt = pczt
        .serialize()
        .map_err(|error| anyhow::anyhow!("serialize mixed original: {error:?}"))?;
    Ok(MixedPoolFixture {
        base_pczt,
        signer_pczt,
        account_ufvk,
        required_signatures,
        effect_hash,
    })
}

/// Proofs belong only to the online host, never to the signer dependency graph.
pub fn prove_mixed_pool_fixture(fixture: &MixedPoolFixture) -> Result<Vec<u8>> {
    static KEY: OnceLock<orchard::circuit::ProvingKey> = OnceLock::new();
    let key = KEY.get_or_init(|| {
        orchard::circuit::ProvingKey::build(orchard::circuit::OrchardCircuitVersion::PostNu6_3)
    });
    let original = Pczt::parse(&fixture.base_pczt)
        .map_err(|error| anyhow::anyhow!("parse mixed original: {error:?}"))?;
    Prover::new(original)
        .create_orchard_proof(key)
        .map_err(|error| anyhow::anyhow!("prove Orchard bundle: {error:?}"))?
        .create_ironwood_proof(key)
        .map_err(|error| anyhow::anyhow!("prove Ironwood bundle: {error:?}"))?
        .finish()
        .serialize()
        .map_err(|error| anyhow::anyhow!("serialize mixed proofs: {error:?}"))
}
