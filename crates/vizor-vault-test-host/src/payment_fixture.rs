//! Public synthetic ordinary payments of the canonical vault account, built
//! live in any size a signing round admits.
//!
//! One [`Payment`] spends Orchard notes, Ironwood notes and P2PKH coins of the
//! account, pays external Ironwood receivers and P2PKH addresses, and returns
//! Ironwood change or an ephemeral coin for a TEX payment. Payments of one
//! request take distinct inputs through their offsets, so many of them fill a
//! request. Nothing is proved; the signer view is the SDK's compact redaction.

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
use transparent::{
    address::TransparentAddress,
    bundle::{OutPoint, TxOut},
    keys::{AccountPubKey, NonHardenedChildIndex, TransparentKeyScope},
    pczt::Bip32Derivation,
};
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

use crate::fixture::{
    SYNTHETIC_RECIPIENT_SEED, SYNTHETIC_VAULT_SEED, SyntheticNu8Schedule, synthetic_schedule,
};

/// The value of every external payment, in zatoshis.
pub const PAID_ZAT: u64 = 100_000;

/// One synthetic payment. Every count may be zero, but Ironwood change, the
/// transparent change or an ephemeral coin takes what the payments and fee
/// leave.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Payment {
    /// Orchard notes of the account, each of `input_zat`.
    pub orchard_notes: usize,
    /// The Orchard notes are change the account received at internal
    /// addresses, not payments to external ones.
    pub internal_orchard_notes: bool,
    /// Ironwood notes of the account, each of `input_zat`.
    pub ironwood_notes: usize,
    /// P2PKH coins at the account's first external key, each of `input_zat`.
    pub coins: usize,
    pub input_zat: u64,
    /// External Ironwood receivers, each paid [`PAID_ZAT`].
    pub recipients: usize,
    /// External P2PKH addresses, each paid [`PAID_ZAT`].
    pub transparent_recipients: usize,
    /// Internal Ironwood change outputs of the account.
    pub change: usize,
    /// Returns the remainder to the account's second external P2PKH address
    /// instead of Ironwood change.
    pub transparent_change: bool,
    /// Pays this value to the account's ephemeral key of this index, the first
    /// step of a TEX payment.
    pub ephemeral: Option<(u32, u64)>,
    /// Bytes of a text memo on every external Ironwood payment; zero leaves
    /// it empty.
    pub recipient_memo_bytes: usize,
    /// Attaches the account's ZIP 32 key path to every Orchard and Ironwood
    /// spend that needs a signature, as the SDK does for an account whose
    /// derivation it knows.
    pub spend_derivations: bool,
    /// The index of this payment's first recipient among the request's.
    pub first_recipient: usize,
    /// The index of this payment's first note and coin among the request's.
    pub first_input: usize,
    /// The output index of the first coin. The next ones count up from it.
    pub first_coin_output: u32,
}

impl Payment {
    fn inputs(&self) -> u64 {
        (self.orchard_notes + self.ironwood_notes + self.coins).max(1) as u64
    }

    /// The whole money supply spread over the inputs, the widest coin output
    /// indices and a key path on every spend: no payment of these counts has
    /// a larger PCZT.
    pub fn widest(mut self) -> Self {
        self.input_zat = vizor_vault_protocol::signing_limits::MAX_MONEY / self.inputs();
        self.first_coin_output = u32::MAX - 63;
        self.spend_derivations = true;
        self
    }

    /// Enough for every payment and a generous fee, spread over the inputs.
    pub fn funded(mut self) -> Self {
        let inputs = self.inputs();
        let paid = (self.recipients + self.transparent_recipients) as u64 * PAID_ZAT
            + self.ephemeral.map_or(0, |(_, value)| value);
        self.input_zat = (paid + 2_000_000).div_ceil(inputs) + 100_000;
        self
    }
}

/// The ephemeral coin a payment creates for a TEX payment.
#[derive(Clone, Debug)]
pub struct EphemeralCoin {
    pub index: u32,
    pub output_index: u32,
    pub value_zat: u64,
    pub txid: [u8; 32],
    pub public_key: [u8; 33],
}

/// One built payment.
pub struct BuiltPayment {
    pub original_pczt: Vec<u8>,
    pub signer_pczt: Vec<u8>,
    /// The unified address of each external Ironwood receiver, in order.
    pub recipient_addresses: Vec<String>,
    pub orchard_actions: usize,
    pub ironwood_actions: usize,
    pub fee_zat: u64,
    pub ephemeral: Option<EphemeralCoin>,
}

/// The canonical account's keys on one network.
struct Keys {
    params: SyntheticNu8Schedule,
    coin_type: u32,
    fvk: FullViewingKey,
    recipient: FullViewingKey,
    transparent: AccountPubKey,
    fingerprint: [u8; 32],
}

impl Keys {
    fn new(network: vizor_vault_protocol::NetworkId) -> Result<Self> {
        Self::from_seed(network, &SYNTHETIC_VAULT_SEED)
    }

    fn from_seed(network: vizor_vault_protocol::NetworkId, seed: &[u8]) -> Result<Self> {
        let params = synthetic_schedule(network);
        let coin_type = params.network_type().coin_type();
        let account = zip32::AccountId::ZERO;
        let fvk = FullViewingKey::from(
            &SpendingKey::from_zip32_seed(seed, coin_type, account)
                .map_err(|_| anyhow::anyhow!("derive synthetic vault key"))?,
        );
        let recipient = FullViewingKey::from(
            &SpendingKey::from_zip32_seed(&SYNTHETIC_RECIPIENT_SEED, coin_type, account)
                .map_err(|_| anyhow::anyhow!("derive synthetic recipient key"))?,
        );
        let transparent = transparent::keys::AccountPrivKey::from_seed(&params, seed, account)
            .map_err(|error| anyhow::anyhow!("derive synthetic transparent key: {error:?}"))?
            .to_account_pubkey();
        let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(seed)
            .context("synthetic seed fingerprint")?
            .to_bytes();
        Ok(Self {
            params,
            coin_type,
            fvk,
            recipient,
            transparent,
            fingerprint,
        })
    }

    /// A transparent key of the account and its derivation.
    fn transparent_key(
        &self,
        scope: TransparentKeyScope,
        branch: u32,
        index: u32,
    ) -> Result<(secp256k1::PublicKey, Bip32Derivation)> {
        let public_key = self
            .transparent
            .derive_address_pubkey(
                scope,
                NonHardenedChildIndex::from_index(index).context("address index")?,
            )
            .map_err(|error| anyhow::anyhow!("derive synthetic address key: {error:?}"))?;
        let derivation = Bip32Derivation::parse(
            self.fingerprint,
            vec![
                44 | 1 << 31,
                self.coin_type | 1 << 31,
                1 << 31,
                branch,
                index,
            ],
        )
        .map_err(|error| anyhow::anyhow!("synthetic derivation path: {error:?}"))?;
        Ok((public_key, derivation))
    }

    fn unified(&self, receiver: orchard::Address) -> String {
        zcash_keys::address::UnifiedAddress::from_receivers(Some(receiver), None, None, None, None)
            .expect("an Orchard receiver forms a unified address")
            .encode(&self.params)
    }
}

/// A distinct public outpoint for coin `n` of the request.
fn coin_outpoint(n: usize, first_output: u32) -> OutPoint {
    let mut seed = b"vault synthetic coin ".to_vec();
    seed.extend_from_slice(&(n as u64).to_le_bytes());
    OutPoint::new(crate::fixture::sha256(&seed), first_output + (n % 7) as u32)
}

/// A distinct external P2PKH address for recipient `n` of the request.
fn transparent_recipient(n: usize) -> TransparentAddress {
    let mut hash = [0x7d; 20];
    hash[..8].copy_from_slice(&(n as u64).to_le_bytes());
    TransparentAddress::PublicKeyHash(hash)
}

/// Builds one payment at the given target height.
pub fn build_payment(
    network: vizor_vault_protocol::NetworkId,
    target_height: u32,
    payment: Payment,
) -> Result<BuiltPayment> {
    build_for_keys(network, target_height, payment, &Keys::new(network)?)
}

fn build_for_keys(
    network: vizor_vault_protocol::NetworkId,
    target_height: u32,
    payment: Payment,
    keys: &Keys,
) -> Result<BuiltPayment> {
    let Payment {
        orchard_notes,
        internal_orchard_notes,
        ironwood_notes,
        coins,
        input_zat,
        recipients,
        transparent_recipients,
        change,
        transparent_change,
        ephemeral,
        recipient_memo_bytes,
        spend_derivations,
        first_recipient,
        first_input,
        first_coin_output,
    } = payment;
    ensure!(
        orchard_notes + ironwood_notes + coins > 0,
        "a payment spends something"
    );
    ensure!(
        change > 0 || transparent_change || ephemeral.is_some(),
        "change or an ephemeral coin takes the remainder"
    );
    ensure!(!(transparent_change && change > 0), "one kind of change");
    let params = keys.params;
    let memo = if recipient_memo_bytes == 0 {
        MemoBytes::empty()
    } else {
        MemoBytes::from_bytes(&vec![b'm'; recipient_memo_bytes]).context("recipient memo")?
    };
    let receivers: Vec<_> = (0..recipients)
        .map(|i| {
            keys.recipient
                .address_at((1_000 + first_recipient + i) as u32, Scope::External)
        })
        .collect();
    let recipient_addresses: Vec<String> = receivers.iter().map(|r| keys.unified(*r)).collect();
    let paid_transparent: Vec<_> = (0..transparent_recipients)
        .map(|i| transparent_recipient(first_recipient + i))
        .collect();
    let orchard = (orchard_notes > 0)
        .then(|| {
            funding_notes(
                &keys.fvk,
                true,
                if internal_orchard_notes {
                    Scope::Internal
                } else {
                    Scope::External
                },
                first_input..first_input + orchard_notes,
                input_zat,
                target_height,
            )
        })
        .transpose()?;
    let ironwood = (ironwood_notes > 0)
        .then(|| {
            funding_notes(
                &keys.fvk,
                false,
                Scope::External,
                first_input..first_input + ironwood_notes,
                input_zat,
                target_height,
            )
        })
        .transpose()?;
    let (coin_key, _) = keys.transparent_key(TransparentKeyScope::EXTERNAL, 0, 0)?;
    let coin_script = TransparentAddress::from_pubkey(&coin_key).script();
    let (own_key, _) = keys.transparent_key(TransparentKeyScope::EXTERNAL, 0, 1)?;
    let own_address = TransparentAddress::from_pubkey(&own_key);
    let ephemeral_key = ephemeral
        .map(|(index, _)| keys.transparent_key(TransparentKeyScope::EPHEMERAL, 2, index))
        .transpose()?
        .map(|(key, _)| key);
    let has_ironwood = ironwood.is_some() || recipients + change > 0;

    let build = |change_zat: &[u64]| {
        let mut builder = Builder::new(
            params,
            target_height.into(),
            BuildConfig::Standard {
                sapling_anchor: None,
                orchard_anchor: orchard.as_ref().map(|(anchor, _)| *anchor),
                ironwood_anchor: match &ironwood {
                    Some((anchor, _)) => Some(*anchor),
                    None => has_ironwood.then(orchard::Anchor::empty_tree),
                },
                orchard_padding: BundlePadding::DEFAULT,
                ironwood_padding: BundlePadding::DEFAULT,
            },
        );
        for (note, path) in orchard.iter().flat_map(|(_, notes)| notes) {
            builder
                .add_orchard_spend::<Infallible>(keys.fvk.clone(), *note, path.clone())
                .map_err(|error| anyhow::anyhow!("add Orchard spend: {error:?}"))?;
        }
        for (note, path) in ironwood.iter().flat_map(|(_, notes)| notes) {
            builder
                .add_ironwood_spend::<Infallible>(keys.fvk.clone(), *note, path.clone())
                .map_err(|error| anyhow::anyhow!("add Ironwood spend: {error:?}"))?;
        }
        for n in first_input..first_input + coins {
            builder
                .add_transparent_p2pkh_input(
                    coin_key,
                    coin_outpoint(n, first_coin_output),
                    TxOut::new(
                        Zatoshis::from_u64(input_zat).context("coin value")?,
                        coin_script.clone().into(),
                    ),
                )
                .map_err(|error| anyhow::anyhow!("add coin: {error}"))?;
        }
        for receiver in &receivers {
            builder
                .add_ironwood_output::<Infallible>(
                    Some(keys.fvk.to_ovk(Scope::External)),
                    *receiver,
                    Zatoshis::const_from_u64(PAID_ZAT),
                    memo.clone(),
                )
                .map_err(|error| anyhow::anyhow!("add Ironwood payment: {error:?}"))?;
        }
        for address in &paid_transparent {
            builder
                .add_transparent_output(address, Zatoshis::const_from_u64(PAID_ZAT))
                .map_err(|error| anyhow::anyhow!("add transparent payment: {error:?}"))?;
        }
        if let (Some((_, value)), Some(key)) = (ephemeral, &ephemeral_key) {
            builder
                .add_transparent_output(
                    &TransparentAddress::from_pubkey(key),
                    Zatoshis::from_u64(value).context("ephemeral value")?,
                )
                .map_err(|error| anyhow::anyhow!("add ephemeral coin: {error:?}"))?;
        }
        if transparent_change {
            builder
                .add_transparent_output(
                    &own_address,
                    Zatoshis::from_u64(change_zat.first().copied().unwrap_or(0))
                        .context("transparent change value")?,
                )
                .map_err(|error| anyhow::anyhow!("add transparent change: {error:?}"))?;
            return Ok::<_, anyhow::Error>(builder);
        }
        for (i, value) in change_zat.iter().enumerate() {
            builder
                .add_ironwood_output::<Infallible>(
                    Some(keys.fvk.to_ovk(Scope::Internal)),
                    keys.fvk.address_at(i as u32, Scope::Internal),
                    Zatoshis::from_u64(*value).context("change value")?,
                    MemoBytes::empty(),
                )
                .map_err(|error| anyhow::anyhow!("add change: {error:?}"))?;
        }
        Ok::<_, anyhow::Error>(builder)
    };

    let rule = FeeRule::standard();
    let fee_zat = build(&vec![0; change.max(usize::from(transparent_change))])?
        .get_fee(&rule)
        .map_err(|error| anyhow::anyhow!("payment fee: {error:?}"))?
        .into_u64();
    let input = input_zat
        .checked_mul((orchard_notes + ironwood_notes + coins) as u64)
        .context("input total")?;
    let remainder = input
        .checked_sub(PAID_ZAT * (recipients + transparent_recipients) as u64)
        .and_then(|value| value.checked_sub(ephemeral.map_or(0, |(_, value)| value)))
        .and_then(|value| value.checked_sub(fee_zat))
        .context("the inputs do not cover the payments and fee")?;
    let change_zat = if transparent_change {
        vec![remainder]
    } else if change == 0 {
        ensure!(remainder == 0, "an ephemeral-only payment spends exactly");
        Vec::new()
    } else {
        let share = remainder / change as u64;
        let mut values = vec![share; change];
        values[0] += remainder - share * change as u64;
        values
    };

    let built = build(&change_zat)?
        .build_for_pczt(StdRng::from_seed([0x9c; 32]), &rule)
        .map_err(|error| anyhow::anyhow!("build payment PCZT: {error:?}"))?;
    let recipient_indices = (0..recipients)
        .map(|i| {
            built
                .ironwood_meta
                .output_action_index(i)
                .context("recipient action index")
        })
        .collect::<Result<Vec<_>>>()?;
    // Transparent outputs keep their order: the payments, then the ephemeral
    // coin or the transparent change.
    let transparent_outputs =
        transparent_recipients + usize::from(ephemeral.is_some()) + usize::from(transparent_change);
    let mut own_derivation = transparent_change
        .then(|| keys.transparent_key(TransparentKeyScope::EXTERNAL, 0, 1))
        .transpose()?;
    let own_user_address = zcash_keys::address::Address::Transparent(own_address).encode(&params);
    let created = Creator::build_from_parts(built.pczt_parts).context("create payment PCZT")?;
    let ephemeral_address = ephemeral_key.as_ref().map(|key| {
        zcash_keys::address::Address::Transparent(TransparentAddress::from_pubkey(key))
            .encode(&params)
    });
    let mut coin_derivations = (0..coins)
        .map(|_| Ok(keys.transparent_key(TransparentKeyScope::EXTERNAL, 0, 0)?.1))
        .collect::<Result<Vec<_>>>()?;
    let mut ephemeral_derivation = ephemeral
        .map(|(index, _)| keys.transparent_key(TransparentKeyScope::EPHEMERAL, 2, index))
        .transpose()?;
    let updated = Updater::new(created)
        .update_ironwood_with(|mut bundle| {
            for (index, address) in recipient_indices.iter().zip(&recipient_addresses) {
                bundle.update_action_with(*index, |mut action| {
                    action.set_output_user_address(address.clone());
                    Ok(())
                })?;
            }
            Ok(())
        })
        .map_err(|error| anyhow::anyhow!("attach recipient addresses: {error:?}"))?
        .update_transparent_with(|mut bundle| {
            for (index, derivation) in coin_derivations.drain(..).enumerate() {
                bundle.update_input_with(index, |mut input| {
                    input.set_bip32_derivation(coin_key.serialize(), derivation);
                    Ok(())
                })?;
            }
            for (position, address) in paid_transparent.iter().enumerate() {
                bundle.update_output_with(position, |mut output| {
                    output.set_user_address(
                        zcash_keys::address::Address::Transparent(*address).encode(&params),
                    );
                    Ok(())
                })?;
            }
            for position in transparent_recipients..transparent_outputs {
                bundle.update_output_with(position, |mut output| {
                    if let Some((key, derivation)) = own_derivation.take() {
                        output.set_bip32_derivation(key.serialize(), derivation);
                        output.set_user_address(own_user_address.clone());
                    } else if let Some((key, derivation)) = ephemeral_derivation.take() {
                        output.set_bip32_derivation(key.serialize(), derivation);
                        if let Some(address) = &ephemeral_address {
                            output.set_user_address(address.clone());
                        }
                    }
                    Ok(())
                })?;
            }
            Ok(())
        })
        .map_err(|error| anyhow::anyhow!("attach transparent metadata: {error:?}"))?
        .finish();
    let pczt = IoFinalizer::new(updated)
        .finalize_io()
        .map_err(|error| anyhow::anyhow!("finalize payment IO: {error:?}"))?;
    let pczt = if spend_derivations {
        attach_spend_derivations(network, pczt)?
    } else {
        pczt
    };
    finish(pczt, recipient_addresses, fee_zat, |original| {
        let Some(((index, value), key)) = ephemeral.zip(ephemeral_key) else {
            return Ok(None);
        };
        Ok(Some(EphemeralCoin {
            index,
            output_index: transparent_recipients as u32,
            value_zat: value,
            txid: crate::fixture::effect_hash(original)?,
            public_key: key.serialize(),
        }))
    })
}

/// Attaches the canonical account's ZIP 32 key path to every shielded spend of
/// an IO-finalized PCZT that needs a signature, as the SDK's
/// `create_pczt_from_proposal` does for an account whose derivation it knows.
pub fn attach_spend_derivations(
    network: vizor_vault_protocol::NetworkId,
    pczt: pczt::Pczt,
) -> Result<pczt::Pczt> {
    let keys = Keys::new(network)?;
    let path = || vec![32 | 1 << 31, keys.coin_type | 1 << 31, 1 << 31];
    let orchard = |mut bundle: orchard::pczt::Updater<'_>| {
        let unsigned: Vec<_> = bundle
            .bundle()
            .actions()
            .iter()
            .map(|action| action.spend().spend_auth_sig().is_none())
            .collect();
        for index in (0..unsigned.len()).filter(|&index| unsigned[index]) {
            bundle.update_action_with(index, |mut action| {
                action.set_spend_zip32_derivation(
                    orchard::pczt::Zip32Derivation::parse(keys.fingerprint, path())
                        .expect("a hardened path"),
                );
                Ok(())
            })?;
        }
        Ok(())
    };
    Ok(Updater::new(pczt)
        .update_orchard_with(orchard)
        .map_err(|error| anyhow::anyhow!("derive Orchard spends: {error:?}"))?
        .update_ironwood_with(orchard)
        .map_err(|error| anyhow::anyhow!("derive Ironwood spends: {error:?}"))?
        .update_sapling_with(|mut bundle| {
            // A dummy spend already has its proof generation key.
            let real: Vec<_> = bundle
                .bundle()
                .spends()
                .iter()
                .map(|spend| spend.proof_generation_key().is_none())
                .collect();
            for index in (0..real.len()).filter(|&index| real[index]) {
                bundle.update_spend_with(index, |mut spend| {
                    spend.set_zip32_derivation(
                        sapling::pczt::Zip32Derivation::parse(keys.fingerprint, path())
                            .expect("a hardened path"),
                    );
                    Ok(())
                })?;
            }
            Ok(())
        })
        .map_err(|error| anyhow::anyhow!("derive Sapling spends: {error:?}"))?
        .finish())
}

fn finish(
    pczt: pczt::Pczt,
    recipient_addresses: Vec<String>,
    fee_zat: u64,
    ephemeral: impl FnOnce(&[u8]) -> Result<Option<EphemeralCoin>>,
) -> Result<BuiltPayment> {
    let orchard_actions = pczt.orchard().actions().len();
    let ironwood_actions = pczt.ironwood().actions().len();
    // A large payment's original exceeds the host helper's online budget;
    // only the compact signer view crosses to Vault.
    let signer_pczt = zcash_client_backend::data_api::wallet::redact_pczt_for_signer(
        &pczt,
        zcash_client_backend::data_api::wallet::SignerView::Compact,
    )
    .serialize()
    .map_err(|error| anyhow::anyhow!("serialize signer view: {error:?}"))?;
    let original_pczt = pczt
        .serialize()
        .map_err(|error| anyhow::anyhow!("serialize payment PCZT: {error:?}"))?;
    let ephemeral = ephemeral(&original_pczt)?;
    Ok(BuiltPayment {
        original_pczt,
        signer_pczt,
        recipient_addresses,
        orchard_actions,
        ironwood_actions,
        fee_zat,
        ephemeral,
    })
}

/// The second step of a TEX payment: `parent`'s ephemeral coin, less the
/// ZIP 317 minimum fee, to a TEX address.
pub fn build_tex_payment(
    network: vizor_vault_protocol::NetworkId,
    target_height: u32,
    parent: &EphemeralCoin,
    tex: [u8; 20],
) -> Result<BuiltPayment> {
    let keys = Keys::new(network)?;
    let key = keys.transparent_key(TransparentKeyScope::EPHEMERAL, 2, parent.index)?;
    spend_coin(&keys, target_height, parent, tex, key)
}

/// Two separately approved transactions use a regular receiving key. A
/// temporary key may only be used when both legs are in the same request.
pub(super) fn receiving_key_pair(
    network: vizor_vault_protocol::NetworkId,
    seed: &[u8],
) -> Result<crate::round_tex_fixture::RoundTexFixtureBuild> {
    let keys = Keys::from_seed(network, seed)?;
    let height = crate::fixture::synthetic_nu6_3_target_height(network)?;
    let parent = build_for_keys(
        network,
        height,
        Payment {
            orchard_notes: 1,
            input_zat: 100_000,
            transparent_change: true,
            ..Payment::default()
        },
        &keys,
    )?;
    let key = keys.transparent_key(TransparentKeyScope::EXTERNAL, 0, 1)?;
    let coin = EphemeralCoin {
        index: 1,
        output_index: 0,
        value_zat: 100_000 - parent.fee_zat,
        txid: crate::fixture::effect_hash(&parent.original_pczt)?,
        public_key: key.0.serialize(),
    };
    let tex = [0x51; 20];
    let child = spend_coin(&keys, height, &coin, tex, key)?;
    let pczt = pczt::Pczt::parse(&parent.original_pczt).map_err(|e| anyhow::anyhow!("{e:?}"))?;
    Ok(crate::round_tex_fixture::RoundTexFixtureBuild {
        seed: seed.to_vec(),
        funding_pczt: parent.original_pczt,
        payment_pczt: child.original_pczt,
        expiry_height: *pczt.global().expiry_height(),
        ephemeral_output_index: coin.output_index,
        ephemeral_index: coin.index,
        ephemeral_pubkey: coin.public_key,
        tex_address: zcash_keys::address::Address::Tex(tex).encode(&keys.params),
    })
}

fn spend_coin(
    keys: &Keys,
    target_height: u32,
    parent: &EphemeralCoin,
    tex: [u8; 20],
    (key, derivation): (secp256k1::PublicKey, Bip32Derivation),
) -> Result<BuiltPayment> {
    const FEE: u64 = 10_000;
    let params = keys.params;
    ensure!(key.serialize() == parent.public_key, "ephemeral key");
    let mut builder = Builder::new(
        params,
        target_height.into(),
        BuildConfig::Standard {
            sapling_anchor: None,
            orchard_anchor: None,
            ironwood_anchor: None,
            orchard_padding: BundlePadding::DEFAULT,
            ironwood_padding: BundlePadding::DEFAULT,
        },
    );
    builder
        .add_transparent_p2pkh_input(
            key,
            OutPoint::new(parent.txid, parent.output_index),
            TxOut::new(
                Zatoshis::from_u64(parent.value_zat).context("ephemeral value")?,
                TransparentAddress::from_pubkey(&key).script().into(),
            ),
        )
        .map_err(|error| anyhow::anyhow!("add ephemeral coin: {error}"))?;
    builder
        .add_transparent_output(
            &TransparentAddress::PublicKeyHash(tex),
            Zatoshis::from_u64(parent.value_zat - FEE).context("TEX value")?,
        )
        .map_err(|error| anyhow::anyhow!("add TEX payment: {error:?}"))?;
    let built = builder
        .build_for_pczt(StdRng::from_seed([0x9d; 32]), &FeeRule::standard())
        .map_err(|error| anyhow::anyhow!("build TEX PCZT: {error:?}"))?;
    let tex_address = zcash_keys::address::Address::Tex(tex).encode(&params);
    let created = Creator::build_from_parts(built.pczt_parts).context("create TEX PCZT")?;
    let mut derivation = Some(derivation);
    let updated = Updater::new(created)
        .update_transparent_with(|mut bundle| {
            bundle.update_input_with(0, |mut input| {
                if let Some(derivation) = derivation.take() {
                    input.set_bip32_derivation(key.serialize(), derivation);
                }
                Ok(())
            })?;
            bundle.update_output_with(0, |mut output| {
                output.set_user_address(tex_address.clone());
                Ok(())
            })
        })
        .map_err(|error| anyhow::anyhow!("attach TEX metadata: {error:?}"))?
        .finish();
    let pczt = IoFinalizer::new(updated)
        .finalize_io()
        .map_err(|error| anyhow::anyhow!("finalize TEX IO: {error:?}"))?;
    finish(pczt, Vec::new(), FEE, |_| Ok(None))
}

/// Public notes of `fvk` with genuine commitments and witnesses in one tree,
/// so they share an anchor. Orchard and Ironwood keep their distinct note
/// versions.
fn funding_notes(
    fvk: &FullViewingKey,
    orchard_pool: bool,
    scope: Scope,
    notes: std::ops::Range<usize>,
    note_zat: u64,
    target_height: u32,
) -> Result<(
    orchard::Anchor,
    Vec<(orchard::Note, orchard::tree::MerklePath)>,
)> {
    let version = if orchard_pool {
        orchard::bundle::BundleVersion::orchard_v3()
    } else {
        orchard::bundle::BundleVersion::ironwood_v3()
    };
    let incoming = fvk.to_ivk(scope).prepare();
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
        let address = fvk.address_at(i as u32, scope);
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

/// Match the wallet's compact request. Dummy spends need their random keys.
pub fn without_account_fvks(bytes: &[u8]) -> Vec<u8> {
    let parsed = pczt::Pczt::parse(bytes).unwrap();
    let strip = |mut bundle: pczt::roles::redactor::orchard::OrchardRedactor<'_>,
                 source: &pczt::orchard::Bundle| {
        for (index, action) in source.actions().iter().enumerate() {
            if action.spend().spend_auth_sig().is_none() {
                bundle.redact_action(index, |mut a| a.clear_spend_fvk());
            }
        }
    };
    pczt::roles::redactor::Redactor::new(parsed.clone())
        .redact_orchard_with(|b| strip(b, parsed.orchard()))
        .redact_ironwood_with(|b| strip(b, parsed.ironwood()))
        .finish()
        .serialize()
        .unwrap()
}
