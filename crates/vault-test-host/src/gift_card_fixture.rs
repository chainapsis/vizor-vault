//! Public synthetic Gift Card group PCZTs: one transaction that pays many
//! external Orchard-receiver addresses from the canonical vault account.
//!
//! The shape follows a Vizor Wallet Gift Card group: every card is an
//! Ironwood output with an empty memo, change returns as up to a few internal
//! Ironwood outputs, and the funding notes come from one pool. Nothing is
//! proved; the signer view is the SDK's compact redaction.

use std::convert::Infallible;

use anyhow::{Context, Result, ensure};
use incrementalmerkletree::Retention;
use orchard::{
    keys::{FullViewingKey, Scope, SpendingKey},
    tree::MerkleHashOrchard,
};
use pczt::roles::{creator::Creator, io_finalizer::IoFinalizer, updater::Updater};
use rand::{SeedableRng, rngs::StdRng};
use shardtree::{ShardTree, store::memory::MemoryShardStore};
use zcash_note_encryption::try_note_decryption;
use zcash_primitives::transaction::{
    builder::{BuildConfig, Builder, BundlePadding},
    fees::zip317::FeeRule,
};
use zcash_protocol::{
    consensus::{NetworkConstants, Parameters},
    memo::MemoBytes,
    value::Zatoshis,
};

use crate::fixture::{SYNTHETIC_RECIPIENT_SEED, SYNTHETIC_VAULT_SEED, synthetic_schedule};

/// The pool whose notes fund a group.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum GiftCardFunding {
    Orchard,
    Ironwood,
}

/// The value of every synthetic card, in zatoshis.
pub const GIFT_CARD_ZAT: u64 = 100_000;

/// One synthetic group.
pub struct GiftCardGroup {
    pub original_pczt: Vec<u8>,
    pub signer_pczt: Vec<u8>,
    pub card_addresses: Vec<String>,
    pub orchard_actions: usize,
    pub ironwood_actions: usize,
    pub fee_zat: u64,
}

/// One transaction of a group that may be split into several. Transactions
/// of one signing request take distinct cards and distinct notes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct GiftCardTransaction {
    pub funding: GiftCardFunding,
    /// Equal notes of `note_zat` in `funding`'s pool.
    pub notes: usize,
    pub note_zat: u64,
    pub cards: usize,
    /// Internal change outputs.
    pub change: usize,
    /// The index of this transaction's first card in the group.
    pub first_card: usize,
    /// The index of this transaction's first funding note.
    pub first_note: usize,
    /// Bytes of a text memo on every card; zero leaves the memo empty.
    pub card_memo_bytes: usize,
}

/// Builds a group of `cards` cards and `change` internal change outputs,
/// funded by `notes` equal notes of `note_zat` in `funding`'s pool, at the
/// given target height.
pub fn build_gift_card_group(
    network: vault_protocol::NetworkId,
    target_height: u32,
    funding: GiftCardFunding,
    notes: usize,
    note_zat: u64,
    cards: usize,
    change: usize,
) -> Result<GiftCardGroup> {
    let transaction = GiftCardTransaction {
        funding,
        notes,
        note_zat,
        cards,
        change,
        first_card: 0,
        first_note: 0,
        card_memo_bytes: 0,
    };
    build_gift_card_transaction(network, target_height, transaction)
}

/// Builds one transaction of a group.
pub fn build_gift_card_transaction(
    network: vault_protocol::NetworkId,
    target_height: u32,
    transaction: GiftCardTransaction,
) -> Result<GiftCardGroup> {
    let GiftCardTransaction {
        funding,
        notes,
        note_zat,
        cards,
        change,
        first_card,
        first_note,
        card_memo_bytes,
    } = transaction;
    let card_memo = if card_memo_bytes == 0 {
        MemoBytes::empty()
    } else {
        MemoBytes::from_bytes(&vec![b'm'; card_memo_bytes]).context("card memo")?
    };
    ensure!(notes > 0 && cards > 0 && change > 0, "empty group");
    let params = synthetic_schedule(network);
    let coin = params.network_type().coin_type();
    let fvk = FullViewingKey::from(
        &SpendingKey::from_zip32_seed(&SYNTHETIC_VAULT_SEED, coin, zip32::AccountId::ZERO)
            .map_err(|_| anyhow::anyhow!("derive synthetic vault key"))?,
    );
    let recipient = FullViewingKey::from(
        &SpendingKey::from_zip32_seed(&SYNTHETIC_RECIPIENT_SEED, coin, zip32::AccountId::ZERO)
            .map_err(|_| anyhow::anyhow!("derive synthetic recipient key"))?,
    );
    let receivers: Vec<_> = (0..cards)
        .map(|i| recipient.address_at((1_000 + first_card + i) as u32, Scope::External))
        .collect();
    let card_addresses: Vec<String> = receivers
        .iter()
        .map(|receiver| {
            zcash_keys::address::UnifiedAddress::from_receivers(
                Some(*receiver),
                None,
                None,
                None,
                None,
            )
            .expect("an Orchard receiver forms a unified address")
            .encode(&params)
        })
        .collect();
    let (anchor, witnessed) = funding_notes(
        &fvk,
        funding,
        first_note..first_note + notes,
        note_zat,
        target_height,
    )?;
    let orchard_pool = funding == GiftCardFunding::Orchard;

    let build = |change_zat: &[u64]| {
        let mut builder = Builder::new(
            params,
            target_height.into(),
            BuildConfig::Standard {
                sapling_anchor: None,
                orchard_anchor: orchard_pool.then_some(anchor),
                ironwood_anchor: Some(if orchard_pool {
                    orchard::Anchor::empty_tree()
                } else {
                    anchor
                }),
                orchard_padding: BundlePadding::DEFAULT,
                ironwood_padding: BundlePadding::DEFAULT,
            },
        );
        for (note, path) in &witnessed {
            if orchard_pool {
                builder.add_orchard_spend::<Infallible>(fvk.clone(), *note, path.clone())
            } else {
                builder.add_ironwood_spend::<Infallible>(fvk.clone(), *note, path.clone())
            }
            .map_err(|error| anyhow::anyhow!("add funding spend: {error:?}"))?;
        }
        for receiver in &receivers {
            builder
                .add_ironwood_output::<Infallible>(
                    Some(fvk.to_ovk(Scope::External)),
                    *receiver,
                    Zatoshis::const_from_u64(GIFT_CARD_ZAT),
                    card_memo.clone(),
                )
                .map_err(|error| anyhow::anyhow!("add card output: {error:?}"))?;
        }
        for (i, value) in change_zat.iter().enumerate() {
            builder
                .add_ironwood_output::<Infallible>(
                    Some(fvk.to_ovk(Scope::Internal)),
                    fvk.address_at(i as u32, Scope::Internal),
                    Zatoshis::from_u64(*value).context("change value")?,
                    MemoBytes::empty(),
                )
                .map_err(|error| anyhow::anyhow!("add change output: {error:?}"))?;
        }
        Ok::<_, anyhow::Error>(builder)
    };

    let rule = FeeRule::standard();
    let fee_zat = build(&vec![0; change])?
        .get_fee(&rule)
        .map_err(|error| anyhow::anyhow!("group fee: {error:?}"))?
        .into_u64();
    let input = note_zat
        .checked_mul(notes as u64)
        .context("funding total")?;
    let remainder = input
        .checked_sub(GIFT_CARD_ZAT * cards as u64)
        .and_then(|value| value.checked_sub(fee_zat))
        .context("the notes do not cover the cards and fee")?;
    let share = remainder / change as u64;
    let mut change_zat = vec![share; change];
    change_zat[0] += remainder - share * change as u64;

    let built = build(&change_zat)?
        .build_for_pczt(StdRng::from_seed([0x9c; 32]), &rule)
        .map_err(|error| anyhow::anyhow!("build group PCZT: {error:?}"))?;
    let card_indices = (0..cards)
        .map(|i| {
            built
                .ironwood_meta
                .output_action_index(i)
                .context("card action index")
        })
        .collect::<Result<Vec<_>>>()?;
    let created = Creator::build_from_parts(built.pczt_parts).context("create group PCZT")?;
    let updated = Updater::new(created)
        .update_ironwood_with(|mut bundle| {
            for (index, address) in card_indices.iter().zip(&card_addresses) {
                bundle.update_action_with(*index, |mut action| {
                    action.set_output_user_address(address.clone());
                    Ok(())
                })?;
            }
            Ok(())
        })
        .map_err(|error| anyhow::anyhow!("attach card addresses: {error:?}"))?
        .finish();
    let pczt = IoFinalizer::new(updated)
        .finalize_io()
        .map_err(|error| anyhow::anyhow!("finalize group IO: {error:?}"))?;
    let orchard_actions = pczt.orchard().actions().len();
    let ironwood_actions = pczt.ironwood().actions().len();
    // A full group's original exceeds the host helper's online budget; only
    // the compact signer view crosses to Vault.
    let signer_pczt = zcash_client_backend::data_api::wallet::redact_pczt_for_signer(
        &pczt,
        zcash_client_backend::data_api::wallet::SignerView::Compact,
    )
    .serialize()
    .map_err(|error| anyhow::anyhow!("serialize group signer view: {error:?}"))?;
    let original_pczt = pczt
        .serialize()
        .map_err(|error| anyhow::anyhow!("serialize group PCZT: {error:?}"))?;
    Ok(GiftCardGroup {
        original_pczt,
        signer_pczt,
        card_addresses,
        orchard_actions,
        ironwood_actions,
        fee_zat,
    })
}

/// Public notes with genuine commitments and witnesses in one tree, so they
/// share an anchor. Orchard and Ironwood keep their distinct note versions.
fn funding_notes(
    fvk: &FullViewingKey,
    funding: GiftCardFunding,
    notes: std::ops::Range<usize>,
    note_zat: u64,
    target_height: u32,
) -> Result<(
    orchard::Anchor,
    Vec<(orchard::Note, orchard::tree::MerklePath)>,
)> {
    let orchard_pool = funding == GiftCardFunding::Orchard;
    let version = if orchard_pool {
        orchard::bundle::BundleVersion::orchard_v3()
    } else {
        orchard::bundle::BundleVersion::ironwood_v3()
    };
    let incoming = fvk.to_ivk(Scope::External).prepare();
    let mut tree =
        ShardTree::<_, 32, 16>::new(MemoryShardStore::<MerkleHashOrchard, u32>::empty(), 100);
    let mut found = Vec::with_capacity(notes.len());
    for i in notes.clone() {
        let mut builder = orchard::builder::Builder::new(
            orchard::builder::BundleType::DEFAULT,
            version,
            version.default_flags(),
            orchard::Anchor::empty_tree(),
        )
        .map_err(|error| anyhow::anyhow!("funding bundle: {error:?}"))?;
        let address = fvk.address_at(i as u32, Scope::External);
        let value = orchard::value::NoteValue::from_raw(note_zat);
        let memo = MemoBytes::empty().into_bytes();
        if orchard_pool {
            builder.add_change_output(fvk.clone(), None, address, value, memo)
        } else {
            builder.add_output(None, address, value, memo)
        }
        .map_err(|error| anyhow::anyhow!("funding output: {error:?}"))?;
        let mut rng = StdRng::from_seed([(i % 251) as u8 ^ 0x5a; 32]);
        let (bundle, metadata) = builder
            .build::<i64>(&mut rng)
            .map_err(|error| anyhow::anyhow!("build funding bundle: {error:?}"))?
            .context("funding bundle is non-empty")?;
        let action = &bundle.actions()[metadata.output_action_index(0).context("output")?];
        let (note, _, _) = if orchard_pool {
            try_note_decryption(
                &orchard::note_encryption::OrchardDomain::for_action(action),
                &incoming,
                action,
            )
        } else {
            try_note_decryption(
                &orchard::note_encryption::IronwoodDomain::for_action(action),
                &incoming,
                action,
            )
        }
        .context("decrypt funding note")?;
        let cmx: orchard::note::ExtractedNoteCommitment = note.commitment().into();
        tree.append(MerkleHashOrchard::from_cmx(&cmx), Retention::Marked)?;
        found.push(note);
    }
    tree.checkpoint(target_height - 1)?;
    let mut witnessed = Vec::with_capacity(notes.len());
    let mut anchor = None;
    for (position, note) in found.into_iter().enumerate() {
        let path = tree
            .witness_at_checkpoint_depth((position as u64).into(), 0)?
            .context("funding witness")?;
        let cmx: orchard::note::ExtractedNoteCommitment = note.commitment().into();
        let root: orchard::Anchor = path.root(MerkleHashOrchard::from_cmx(&cmx)).into();
        ensure!(*anchor.get_or_insert(root) == root, "one funding anchor");
        witnessed.push((note, path.into()));
    }
    Ok((anchor.context("funding anchor")?, witnessed))
}
