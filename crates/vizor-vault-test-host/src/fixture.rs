use std::{collections::BTreeMap, sync::OnceLock};

use anyhow::{Context, Result, bail, ensure};
use incrementalmerkletree::Retention;
use orchard::tree::MerkleHashOrchard;
use pczt::Pczt;
use pczt::roles::{
    creator::Creator, io_finalizer::IoFinalizer, prover::Prover, redactor::Redactor,
    signer::Signer, signer::SpendAuthSignature, updater::Updater, verifier::Verifier,
};
use rand::{SeedableRng, rngs::StdRng};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use shardtree::{ShardTree, store::memory::MemoryShardStore};
use zcash_note_encryption::try_note_decryption;
use zcash_primitives::transaction::{
    TxId,
    builder::{
        BuildConfig, Builder, BundlePadding, PRE_NU7_DEFAULT_TX_EXPIRY_DELTA, PcztResult,
        default_tx_expiry_delta,
    },
    fees::zip317,
    txid::{TxIdDigester, to_txid},
};
use zcash_protocol::{
    consensus::{
        BlockHeight, BranchId, Network, NetworkConstants, NetworkType, NetworkUpgrade, Parameters,
    },
    memo::{Memo, MemoBytes},
    value::Zatoshis,
};

/// This seed is synthetic test data. It controls no deployed wallet or funds.
pub const SYNTHETIC_SENDER_SEED: [u8; 32] = [0x53; 32];
/// Public 256-bit entropy-zero BIP39 vector with an empty passphrase. No funds.
pub const SYNTHETIC_VAULT_SEED: [u8; 64] = [
    0x40, 0x8b, 0x28, 0x5c, 0x12, 0x38, 0x36, 0x00, 0x4f, 0x4b, 0x88, 0x42, 0xc8, 0x93, 0x24, 0xc1,
    0xf0, 0x13, 0x82, 0x45, 0x0c, 0x0d, 0x43, 0x9a, 0xf3, 0x45, 0xba, 0x7f, 0xc4, 0x9a, 0xcf, 0x70,
    0x54, 0x89, 0xc6, 0xfc, 0x77, 0xdb, 0xd4, 0xe3, 0xdc, 0x1d, 0xd8, 0xcc, 0x6b, 0xc9, 0xf0, 0x43,
    0xdb, 0x8a, 0xda, 0x1e, 0x24, 0x3c, 0x4a, 0x0e, 0xaf, 0xb2, 0x90, 0xd3, 0x99, 0x48, 0x08, 0x40,
];
/// This seed only supplies the fixture's external recipient address.
pub const SYNTHETIC_RECIPIENT_SEED: [u8; 32] = [0x45; 32];

/// Applies the pinned SDK's compact signer-view redaction to a public PCZT.
pub fn signer_view_bytes(original: &[u8]) -> Result<Vec<u8>> {
    use zcash_client_backend::data_api::wallet::{SignerView, redact_pczt_for_signer};

    ensure!(
        original.len() <= 128 * 1024,
        "original exceeds the online PCZT budget"
    );
    let original =
        Pczt::parse(original).map_err(|error| anyhow::anyhow!("original PCZT: {error:?}"))?;
    redact_pczt_for_signer(&original, SignerView::Compact)
        .serialize()
        .map_err(|error| anyhow::anyhow!("SDK signer view: {error:?}"))
}

/// The original synthetic target is retained as an explicit-height case.
pub const ORIGINAL_POST_NU7_TARGET_HEIGHT: u32 = 4_600_000;
const SYNTHETIC_NU6_3_ACTIVATION_OFFSET: u32 = 20;
const SYNTHETIC_NU7_ACTIVATION_OFFSET: u32 = 20;

/// Selects an explicit supported synthetic era from the standard network schedule.
/// This does not alter the height or branch of an incoming signing request.
pub fn synthetic_nu6_3_target_height(network: vizor_vault_protocol::NetworkId) -> Result<u32> {
    let params = match network {
        vizor_vault_protocol::NetworkId::Mainnet => Network::MainNetwork,
        vizor_vault_protocol::NetworkId::Testnet => Network::TestNetwork,
    };
    let activation = params
        .activation_height(NetworkUpgrade::Nu6_3)
        .context("standard NU6.3 activation")?;
    let target_height = u32::from(activation)
        .checked_add(SYNTHETIC_NU6_3_ACTIVATION_OFFSET)
        .context("synthetic NU6.3 target overflow")?;
    let expiry_height = target_height
        .checked_add(PRE_NU7_DEFAULT_TX_EXPIRY_DELTA)
        .context("synthetic NU6.3 expiry overflow")?;
    ensure!(
        BranchId::for_height(&params, target_height.into()) == BranchId::Nu6_3
            && BranchId::for_height(&params, expiry_height.into()) == BranchId::Nu6_3,
        "synthetic target and expiry must remain inside the standard NU6.3 era"
    );
    Ok(target_height)
}

/// Selects a fresh NU7 target from the standard network schedule.
///
/// The target and the builder's default expiry are checked independently so a
/// fixture cannot straddle a consensus branch boundary.
pub fn synthetic_nu7_target_height(network: vizor_vault_protocol::NetworkId) -> Result<u32> {
    let params = match network {
        vizor_vault_protocol::NetworkId::Mainnet => Network::MainNetwork,
        vizor_vault_protocol::NetworkId::Testnet => Network::TestNetwork,
    };
    let activation = params
        .activation_height(NetworkUpgrade::Nu7)
        .context("standard NU7 activation")?;
    let target_height = u32::from(activation)
        .checked_add(SYNTHETIC_NU7_ACTIVATION_OFFSET)
        .context("synthetic NU7 target overflow")?;
    let expiry_height = target_height
        .checked_add(default_tx_expiry_delta(&params, target_height.into()))
        .context("synthetic NU7 expiry overflow")?;
    ensure!(
        BranchId::for_height(&params, target_height.into()) == BranchId::Nu7
            && BranchId::for_height(&params, expiry_height.into()) == BranchId::Nu7,
        "synthetic target and expiry must remain inside the standard NU7 era"
    );
    Ok(target_height)
}

/// NU8 activation in the standard network schedule, for admission boundary tests.
/// This is separate from the synthetic Builder activation below.
pub fn standard_nu8_activation_height(network: vizor_vault_protocol::NetworkId) -> Result<u32> {
    let params = vizor_vault_core::consensus_parameters::network_parameters(network);
    params
        .activation_height(NetworkUpgrade::Nu8)
        .map(u32::from)
        .context("standard NU8 activation")
}

/// Synthetic NU8 activation, independent of the published network schedules.
const SYNTHETIC_NU8_ACTIVATION_HEIGHT: u32 = 20_000_000;
const SYNTHETIC_NU8_ACTIVATION_OFFSET: u32 = 20;

/// The standard network schedule plus a synthetic NU8 activation height.
///
/// Both networks use the same synthetic NU8 height; earlier upgrade heights stay
/// standard. This deliberately overrides each network's published NU8 height.
#[derive(Clone, Copy, Debug)]
pub struct SyntheticNu8Schedule(pub Network);

impl Parameters for SyntheticNu8Schedule {
    fn network_type(&self) -> NetworkType {
        self.0.network_type()
    }

    fn activation_height(&self, nu: NetworkUpgrade) -> Option<BlockHeight> {
        match nu {
            NetworkUpgrade::Nu8 => Some(BlockHeight::from_u32(SYNTHETIC_NU8_ACTIVATION_HEIGHT)),
            other => self.0.activation_height(other),
        }
    }
}

pub fn synthetic_schedule(network: vizor_vault_protocol::NetworkId) -> SyntheticNu8Schedule {
    SyntheticNu8Schedule(match network {
        vizor_vault_protocol::NetworkId::Mainnet => Network::MainNetwork,
        vizor_vault_protocol::NetworkId::Testnet => Network::TestNetwork,
    })
}

/// Selects a target inside the synthetic NU8 era of [`synthetic_schedule`].
pub fn synthetic_nu8_target_height(network: vizor_vault_protocol::NetworkId) -> Result<u32> {
    let params = synthetic_schedule(network);
    let activation = params
        .activation_height(NetworkUpgrade::Nu8)
        .context("synthetic NU8 activation")?;
    let target_height = u32::from(activation)
        .checked_add(SYNTHETIC_NU8_ACTIVATION_OFFSET)
        .context("synthetic NU8 target overflow")?;
    let expiry_height = target_height
        .checked_add(default_tx_expiry_delta(&params, target_height.into()))
        .context("synthetic NU8 expiry overflow")?;
    ensure!(
        BranchId::for_height(&params, target_height.into()) == BranchId::Nu8
            && BranchId::for_height(&params, expiry_height.into()) == BranchId::Nu8,
        "synthetic target and expiry must remain inside the synthetic NU8 era"
    );
    Ok(target_height)
}
pub const INPUT_VALUE: u64 = 1_000_000;
pub const EXTERNAL_VALUE: u64 = 200_000;
pub const CHANGE_VALUE: u64 = 790_000;
pub const FEE_VALUE: u64 = 10_000;
pub const EXTERNAL_MEMO_TEXT: &str = "Seal G1 synthetic external memo";
pub const INDEPENDENT_BATCH_EXTERNAL_VALUES: [u64; 3] = [200_000, 350_000, 100_000];
pub const MULTIPLE_RECIPIENT_VALUES: [u64; 4] = [100_000, 110_000, 120_000, 130_000];
pub const MULTIPLE_RECIPIENT_CHANGE_VALUE: u64 = 515_000;
pub const MULTIPLE_RECIPIENT_FEE_VALUE: u64 = 25_000;
const MULTIPLE_RECIPIENT_MARGINAL_FEE: u64 = 5_000;

#[derive(Clone, Debug)]
pub struct FixtureBuild {
    pub target_height: u32,
    pub base_pczt: Vec<u8>,
    pub signer_pczt: Vec<u8>,
    pub unsupported_batch_pczt: Vec<u8>,
    pub proven_pczt: Vec<u8>,
    pub expected_signing_actions: Vec<ActionLocation>,
    pub effect_hash: [u8; 32],
    pub sender_address: String,
    pub recipient_address: String,
    pub change_address: String,
    pub account_ufvk: String,
    pub dummy_spending_key: [u8; 32],
}

#[derive(Clone, Debug)]
pub struct MultipleRecipientFixtureBuild {
    pub target_height: u32,
    pub base_pczt: Vec<u8>,
    pub signer_pczt: Vec<u8>,
    pub proven_pczt: Vec<u8>,
    pub expected_signing_actions: Vec<ActionLocation>,
    pub effect_hash: [u8; 32],
    pub recipient_addresses: Vec<String>,
    pub change_address: String,
    pub account_ufvk: String,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct ActionLocation {
    pub pool: Pool,
    pub action_index: u32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Pool {
    Orchard,
    Ironwood,
}

/// Produces a canonical, parseable PCZT whose declared Ironwood value sum is
/// the requested value, without changing any other serialized field.
pub fn mutate_ironwood_value_sum(
    pczt_bytes: &[u8],
    magnitude: u64,
    is_negative: bool,
) -> Result<Vec<u8>> {
    find_single_byte_mutation(pczt_bytes, |candidate| {
        *candidate.ironwood().value_sum() == (magnitude, is_negative)
    })
    .context("find single-byte Ironwood value-sum mutation")
}

/// Replaces the padded action's now-stale preauthorization after a mutation
/// that changes the shielded sighash.
pub fn resign_dummy_action(
    pczt_bytes: &[u8],
    action_index: usize,
    dummy_spending_key: [u8; 32],
) -> Result<Vec<u8>> {
    let pczt = Pczt::parse(pczt_bytes)
        .map_err(|e| anyhow::anyhow!("parse PCZT for dummy resigning: {e:?}"))?;
    let unsigned = Redactor::new(pczt)
        .redact_ironwood_with(|mut bundle| {
            bundle.redact_action(action_index, |mut action| {
                action.clear_spend_auth_sig();
            });
        })
        .finish();
    let spending_key = Option::from(orchard::keys::SpendingKey::from_bytes(dummy_spending_key))
        .context("stored dummy spending key is invalid")?;
    let ask = orchard::keys::SpendAuthorizingKey::from(&spending_key);
    let mut signer = Signer::new(unsigned)
        .map_err(|e| anyhow::anyhow!("parse mutated PCZT for signer: {e:?}"))?;
    signer
        .sign_ironwood(action_index, &ask)
        .map_err(|e| anyhow::anyhow!("resign padded Ironwood action: {e:?}"))?;
    Redactor::new(signer.finish())
        .redact_ironwood_with(|mut bundle| bundle.compact_resolvable_fields())
        .finish()
        .serialize()
        .map_err(|e| anyhow::anyhow!("serialize resigned PCZT: {e:?}"))
}

/// Sets the first reserved global modification bit while retaining a valid
/// canonical PCZT encoding.
pub fn set_reserved_tx_modifiable_bit(pczt_bytes: &[u8]) -> Result<Vec<u8>> {
    find_single_byte_mutation(pczt_bytes, |candidate| {
        decode_global_wire(candidate).is_ok_and(|global| global.tx_modifiable == 0x08)
    })
    .context("find single-byte reserved tx_modifiable mutation")
}

/// Adds bounded unknown metadata at both the global and output scopes. These
/// entries are intentionally outside the signing policy and economic review.
pub fn add_unknown_proprietary_metadata(
    pczt_bytes: &[u8],
    output_action_index: usize,
) -> Result<Vec<u8>> {
    let pczt = Pczt::parse(pczt_bytes)
        .map_err(|e| anyhow::anyhow!("parse PCZT for proprietary metadata: {e:?}"))?;
    let updated = Updater::new(pczt)
        .update_global_with(|mut global| {
            global.set_proprietary(
                "seal.test/unknown-global".to_owned(),
                b"bounded global metadata".to_vec(),
            );
        })
        .update_ironwood_with(|mut bundle| {
            bundle.update_action_with(output_action_index, |mut action| {
                action.set_output_proprietary(
                    "seal.test/unknown-output".to_owned(),
                    b"bounded output metadata".to_vec(),
                );
                Ok(())
            })
        })
        .map_err(|e| anyhow::anyhow!("add output proprietary metadata: {e:?}"))?
        .finish();
    Redactor::new(updated)
        .redact_ironwood_with(|mut bundle| bundle.compact_resolvable_fields())
        .finish()
        .serialize()
        .map_err(|e| anyhow::anyhow!("serialize metadata PCZT: {e:?}"))
}

/// Changes one absent dummy-key option into a concrete valid key and verifies
/// after parsing that it was inserted into exactly the requested action.
pub fn inject_dummy_spending_key(pczt_bytes: &[u8], action_index: usize) -> Result<Vec<u8>> {
    let key = orchard::keys::SpendingKey::from_zip32_seed(
        &SYNTHETIC_RECIPIENT_SEED,
        Network::TestNetwork.network_type().coin_type(),
        zip32::AccountId::ZERO,
    )
    .map_err(|e| anyhow::anyhow!("derive injected dummy key: {e:?}"))?;
    let key = key.to_bytes();
    for index in 0..pczt_bytes.len() {
        if pczt_bytes[index] != 0 {
            continue;
        }
        let mut candidate = Vec::with_capacity(pczt_bytes.len() + key.len());
        candidate.extend_from_slice(&pczt_bytes[..index]);
        candidate.push(1);
        candidate.extend_from_slice(key);
        candidate.extend_from_slice(&pczt_bytes[index + 1..]);
        let Ok(parsed) = Pczt::parse(&candidate) else {
            continue;
        };
        let inserted = parsed
            .ironwood()
            .actions()
            .iter()
            .enumerate()
            .filter_map(|(index, action)| action.spend().dummy_sk().as_ref().map(|_| index))
            .collect::<Vec<_>>();
        if inserted == vec![action_index]
            && parsed
                .clone()
                .serialize()
                .is_ok_and(|canonical| canonical == candidate)
        {
            return Ok(candidate);
        }
    }
    bail!("could not inject dummy spending key into action {action_index}")
}

pub fn inject_incorrect_note_commitment(
    pczt_bytes: &[u8],
    action_index: usize,
    incorrect_cmx: [u8; 32],
) -> Result<Vec<u8>> {
    for index in 0..pczt_bytes.len() {
        if pczt_bytes[index] != 0 {
            continue;
        }
        let mut candidate = Vec::with_capacity(pczt_bytes.len() + incorrect_cmx.len());
        candidate.extend_from_slice(&pczt_bytes[..index]);
        candidate.push(1);
        candidate.extend_from_slice(&incorrect_cmx);
        candidate.extend_from_slice(&pczt_bytes[index + 1..]);
        let Ok(parsed) = Pczt::parse(&candidate) else {
            continue;
        };
        if parsed.ironwood().actions()[action_index]
            .output()
            .cmx()
            .as_ref()
            == Some(&incorrect_cmx)
            && parsed
                .clone()
                .serialize()
                .is_ok_and(|canonical| canonical == candidate)
        {
            return Ok(candidate);
        }
    }
    bail!("could not inject incorrect note commitment into action {action_index}")
}

pub fn replace_action_nullifier(
    pczt_bytes: &[u8],
    action_index: usize,
    source_action_index: usize,
) -> Result<Vec<u8>> {
    let parsed = Pczt::parse(pczt_bytes)
        .map_err(|e| anyhow::anyhow!("parse original nullifier PCZT: {e:?}"))?;
    let original = *parsed.ironwood().actions()[action_index]
        .spend()
        .nullifier();
    let replacement = *parsed.ironwood().actions()[source_action_index]
        .spend()
        .nullifier();
    replace_unique_field(pczt_bytes, &original, &replacement, |candidate| {
        candidate.ironwood().actions()[action_index]
            .spend()
            .nullifier()
            == &replacement
    })
    .context("replace action nullifier")
}

/// Replaces the real spend note's rho while retaining its declared nullifier.
/// The replacement comes from another valid action so field parsing succeeds,
/// but nullifier verification must reject the mismatched note.
pub fn replace_action_spend_rho(
    pczt_bytes: &[u8],
    action_index: usize,
    source_action_index: usize,
) -> Result<Vec<u8>> {
    let parsed = Pczt::parse(pczt_bytes)
        .map_err(|e| anyhow::anyhow!("parse original spend-rho PCZT: {e:?}"))?;
    let original = action_spend_rho(parsed.clone(), action_index)?;
    let replacement = action_spend_rho(parsed, source_action_index)?;
    replace_unique_field(pczt_bytes, &original, &replacement, |candidate| {
        action_spend_rho(candidate.clone(), action_index).is_ok_and(|rho| rho == replacement)
    })
    .context("replace action spend rho")
}

fn action_spend_rho(pczt: Pczt, action_index: usize) -> Result<[u8; 32]> {
    let mut rho = None;
    Verifier::new(pczt)
        .with_ironwood::<String, _>(|bundle| {
            rho = bundle.actions()[action_index]
                .spend()
                .rho()
                .as_ref()
                .map(|rho| rho.to_bytes());
            Ok(())
        })
        .map_err(|error| anyhow::anyhow!("parse spend rho: {error:?}"))?;
    rho.context("action spend has rho")
}

pub fn replace_action_randomized_key(
    pczt_bytes: &[u8],
    action_index: usize,
    source_action_index: usize,
) -> Result<Vec<u8>> {
    let parsed = Pczt::parse(pczt_bytes)
        .map_err(|e| anyhow::anyhow!("parse original randomized-key PCZT: {e:?}"))?;
    let original: [u8; 32] = *parsed.ironwood().actions()[action_index].spend().rk();
    let replacement: [u8; 32] = *parsed.ironwood().actions()[source_action_index]
        .spend()
        .rk();
    replace_unique_field(pczt_bytes, &original, &replacement, |candidate| {
        let actual: [u8; 32] = *candidate.ironwood().actions()[action_index].spend().rk();
        actual == replacement
    })
    .context("replace action randomized key")
}

fn replace_unique_field(
    pczt_bytes: &[u8],
    original: &[u8],
    replacement: &[u8],
    predicate: impl Fn(&Pczt) -> bool,
) -> Result<Vec<u8>> {
    ensure!(original.len() == replacement.len(), "field lengths differ");
    for index in 0..=pczt_bytes.len().saturating_sub(original.len()) {
        if &pczt_bytes[index..index + original.len()] != original {
            continue;
        }
        let mut candidate = pczt_bytes.to_vec();
        candidate[index..index + replacement.len()].copy_from_slice(replacement);
        let Ok(parsed) = Pczt::parse(&candidate) else {
            continue;
        };
        if predicate(&parsed)
            && parsed
                .clone()
                .serialize()
                .is_ok_and(|canonical| canonical == candidate)
        {
            return Ok(candidate);
        }
    }
    bail!("could not replace serialized PCZT field")
}

pub fn mutate_transaction_version(pczt_bytes: &[u8], version: u32) -> Result<Vec<u8>> {
    find_single_byte_mutation(pczt_bytes, |candidate| {
        *candidate.global().tx_version() == version
    })
    .context("find single-byte transaction-version mutation")
}

pub fn mutate_consensus_branch(pczt_bytes: &[u8], branch_id: u32) -> Result<Vec<u8>> {
    find_single_byte_mutation(pczt_bytes, |candidate| {
        *candidate.global().consensus_branch_id() == branch_id
    })
    .context("find single-byte consensus-branch mutation")
}

pub fn mutate_expiry_height(pczt_bytes: &[u8], expiry_height: u32) -> Result<Vec<u8>> {
    find_single_byte_mutation(pczt_bytes, |candidate| {
        *candidate.global().expiry_height() == expiry_height
    })
    .context("find single-byte expiry-height mutation")
}

/// Duplicates the v2 Ironwood bundle into the Orchard slot. The resulting
/// encoding is canonical and parseable, while global policy must reject the
/// mixed unsupported pool before either bundle is resolved.
pub fn add_unsupported_orchard_pool(pczt_bytes: &[u8]) -> Result<Vec<u8>> {
    const V2_HEADER: &[u8; 8] = b"PCZT\x02\x00\x00\x00";
    ensure!(
        pczt_bytes.starts_with(V2_HEADER),
        "unsupported-pool mutation requires a v2 PCZT"
    );
    let parsed = Pczt::parse(pczt_bytes)
        .map_err(|error| anyhow::anyhow!("parse baseline v2 PCZT: {error:?}"))?;
    let global = postcard::to_allocvec(parsed.global()).context("encode PCZT global")?;
    let bundle_options = V2_HEADER.len() + global.len();
    ensure!(
        pczt_bytes.get(bundle_options..bundle_options + 4) == Some(&[0, 0, 0, 1]),
        "baseline v2 PCZT must have only its Ironwood option populated"
    );
    let ironwood_bundle = &pczt_bytes[bundle_options + 4..];
    let mut mutated = pczt_bytes[..bundle_options].to_vec();
    mutated.extend_from_slice(&[0, 0, 1]);
    mutated.extend_from_slice(ironwood_bundle);
    mutated.push(1);
    mutated.extend_from_slice(ironwood_bundle);
    let parsed = Pczt::parse(&mutated)
        .map_err(|error| anyhow::anyhow!("parse mixed-pool PCZT: {error:?}"))?;
    ensure!(
        parsed.has_data_in_pool(zcash_protocol::PoolType::ORCHARD)
            && parsed.has_data_in_pool(zcash_protocol::PoolType::IRONWOOD),
        "mixed-pool mutation did not populate both shielded pools"
    );
    ensure!(
        parsed
            .serialize()
            .is_ok_and(|canonical| canonical == mutated),
        "mixed-pool mutation is not canonical"
    );
    Ok(mutated)
}

fn find_single_byte_mutation(
    pczt_bytes: &[u8],
    predicate: impl Fn(&Pczt) -> bool,
) -> Result<Vec<u8>> {
    for index in 0..pczt_bytes.len() {
        for replacement in 0..=u8::MAX {
            if replacement == pczt_bytes[index] {
                continue;
            }
            let mut candidate = pczt_bytes.to_vec();
            candidate[index] = replacement;
            let Ok(parsed) = Pczt::parse(&candidate) else {
                continue;
            };
            if predicate(&parsed)
                && parsed
                    .clone()
                    .serialize()
                    .is_ok_and(|canonical| canonical == candidate)
            {
                return Ok(candidate);
            }
        }
    }
    bail!("no canonical single-byte PCZT mutation matched the predicate")
}

#[derive(Deserialize)]
struct GlobalWire {
    _tx_version: u32,
    _version_group_id: u32,
    _consensus_branch_id: u32,
    _fallback_lock_time: Option<u32>,
    _expiry_height: u32,
    _coin_type: u32,
    tx_modifiable: u8,
    _proprietary: BTreeMap<String, Vec<u8>>,
}

fn decode_global_wire(pczt: &Pczt) -> Result<GlobalWire> {
    let encoded = postcard::to_allocvec(pczt.global()).context("encode PCZT global")?;
    postcard::from_bytes(&encoded).context("decode PCZT global")
}

pub fn build_fixture() -> Result<FixtureBuild> {
    build_fixture_variant(FixtureVariant::Normal, true)
}

pub fn build_nonowned_change_fixture() -> Result<FixtureBuild> {
    build_fixture_variant(FixtureVariant::NonownedChange, false)
}

pub fn build_nonowned_input_fixture() -> Result<FixtureBuild> {
    build_fixture_variant(FixtureVariant::NonownedInput, false)
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum FixtureVariant {
    Normal,
    NonownedChange,
    NonownedInput,
}

struct OrdinaryFixtureValues<'a> {
    ordinal: u8,
    /// The value of the synthetic note that the transaction spends.
    input_value: u64,
    external_value: u64,
    change_value: u64,
    memo_text: &'a str,
    fee_zat: Option<u64>,
}

fn build_fixture_variant(variant: FixtureVariant, create_proof: bool) -> Result<FixtureBuild> {
    build_for_seed(
        variant,
        create_proof,
        &SYNTHETIC_SENDER_SEED,
        true,
        vizor_vault_protocol::NetworkId::Testnet,
        OrdinaryFixtureValues {
            ordinal: 0,
            input_value: INPUT_VALUE,
            external_value: EXTERNAL_VALUE,
            change_value: CHANGE_VALUE,
            memo_text: EXTERNAL_MEMO_TEXT,
            fee_zat: None,
        },
    )
}

pub fn build_vault_fixture() -> Result<FixtureBuild> {
    build_vault_fixture_for_network(vizor_vault_protocol::NetworkId::Testnet)
}

/// Builds the ordinary native-vault fixture for an explicitly selected
/// protocol network. Production code never links this host-only helper.
pub fn build_vault_fixture_for_network(
    network: vizor_vault_protocol::NetworkId,
) -> Result<FixtureBuild> {
    build_for_seed(
        FixtureVariant::Normal,
        true,
        &SYNTHETIC_VAULT_SEED,
        true,
        network,
        OrdinaryFixtureValues {
            ordinal: 0,
            input_value: INPUT_VALUE,
            external_value: EXTERNAL_VALUE,
            change_value: CHANGE_VALUE,
            memo_text: EXTERNAL_MEMO_TEXT,
            fee_zat: None,
        },
    )
}

/// Builds a fresh ordinary native-vault fixture in the standard NU7 era.
///
/// This separate entry point leaves the historical NU6.3 wrapper and its
/// checked-in fixture outputs unchanged.
pub fn build_vault_nu7_fixture_for_network(
    network: vizor_vault_protocol::NetworkId,
) -> Result<FixtureBuild> {
    build_for_seed_at_height(
        FixtureVariant::Normal,
        true,
        &SYNTHETIC_VAULT_SEED,
        true,
        network,
        OrdinaryFixtureValues {
            ordinal: 0,
            input_value: INPUT_VALUE,
            external_value: EXTERNAL_VALUE,
            change_value: CHANGE_VALUE,
            memo_text: EXTERNAL_MEMO_TEXT,
            fee_zat: None,
        },
        synthetic_nu7_target_height(network)?,
    )
}

/// Builds a fresh ordinary native-vault fixture in the synthetic NU8 era.
pub fn build_vault_nu8_fixture_for_network(
    network: vizor_vault_protocol::NetworkId,
) -> Result<FixtureBuild> {
    build_for_seed_at_height(
        FixtureVariant::Normal,
        true,
        &SYNTHETIC_VAULT_SEED,
        true,
        network,
        OrdinaryFixtureValues {
            ordinal: 0,
            input_value: INPUT_VALUE,
            external_value: EXTERNAL_VALUE,
            change_value: CHANGE_VALUE,
            memo_text: EXTERNAL_MEMO_TEXT,
            fee_zat: None,
        },
        synthetic_nu8_target_height(network)?,
    )
}

/// Heights for legacy Builder fixtures. Never substitute NU8 for unscheduled NU9.
pub fn synthetic_target_height(
    network: vizor_vault_protocol::NetworkId,
    branch: vizor_vault_core::SupportedConsensusBranch,
) -> Result<u32> {
    use vizor_vault_core::SupportedConsensusBranch::*;
    match branch {
        Nu6_3 => synthetic_nu6_3_target_height(network),
        Nu7 => synthetic_nu7_target_height(network),
        Nu8 => synthetic_nu8_target_height(network),
        Nu9 => bail!("no NU9 height in the legacy fixture schedule"),
    }
}

/// Builds real SDK commitments for a selected fee without mutating a PCZT.
/// Two padded Ironwood actions make a 2,000-zat fee exactly 1,000 per action.
/// Proof production is unnecessary for the compact signer view returned here.
pub fn build_vault_fee_fixture_for_network(
    network: vizor_vault_protocol::NetworkId,
    branch: vizor_vault_core::SupportedConsensusBranch,
    fee_zat: u64,
    ordinal: u8,
) -> Result<FixtureBuild> {
    let target = synthetic_target_height(network, branch)?;
    let change_value = INPUT_VALUE
        .checked_sub(EXTERNAL_VALUE)
        .and_then(|amount| amount.checked_sub(fee_zat))
        .context("synthetic fixture fee exceeds verified input")?;
    build_for_seed_at_height(
        FixtureVariant::Normal,
        false,
        &SYNTHETIC_VAULT_SEED,
        true,
        network,
        OrdinaryFixtureValues {
            ordinal,
            input_value: INPUT_VALUE,
            external_value: EXTERNAL_VALUE,
            change_value,
            memo_text: EXTERNAL_MEMO_TEXT,
            fee_zat: Some(fee_zat),
        },
        target,
    )
}

/// Builds one ordinary transaction backed by its own synthetic note/nullifier.
/// The ordinal changes note randomness, addresses and transaction randomness
/// while retaining the same canonical account and ordinary transaction policy.
pub fn build_independent_batch_item(ordinal: usize) -> Result<FixtureBuild> {
    build_independent_batch_item_for_seed(&SYNTHETIC_SENDER_SEED, ordinal, false)
}

pub fn build_independent_batch_item_for_seed(
    seed: &[u8],
    ordinal: usize,
    native_vault: bool,
) -> Result<FixtureBuild> {
    build_independent_batch_item_for_seed_and_network(
        seed,
        ordinal,
        native_vault,
        vizor_vault_protocol::NetworkId::Testnet,
    )
}

pub fn build_independent_batch_item_for_seed_and_network(
    seed: &[u8],
    ordinal: usize,
    native_vault: bool,
    network: vizor_vault_protocol::NetworkId,
) -> Result<FixtureBuild> {
    build_independent_batch_item_for_seed_and_network_at_height(
        seed,
        ordinal,
        native_vault,
        network,
        synthetic_nu6_3_target_height(network)?,
    )
}

/// Builds a fresh NU7 independent-bundle member with an ordinal-distinct synthetic note.
pub fn build_independent_batch_nu7_item_for_seed_and_network(
    seed: &[u8],
    ordinal: usize,
    native_vault: bool,
    network: vizor_vault_protocol::NetworkId,
) -> Result<FixtureBuild> {
    build_independent_batch_item_for_seed_and_network_at_height(
        seed,
        ordinal,
        native_vault,
        network,
        synthetic_nu7_target_height(network)?,
    )
}

fn build_independent_batch_item_for_seed_and_network_at_height(
    seed: &[u8],
    ordinal: usize,
    native_vault: bool,
    network: vizor_vault_protocol::NetworkId,
    target_height: u32,
) -> Result<FixtureBuild> {
    let external_value = *INDEPENDENT_BATCH_EXTERNAL_VALUES
        .get(ordinal)
        .context("independent batch fixture ordinal")?;
    let change_value = INPUT_VALUE
        .checked_sub(external_value)
        .and_then(|value| value.checked_sub(FEE_VALUE))
        .context("independent batch fixture amount conservation")?;
    let memo = format!("Independent payment {}", ordinal + 1);
    build_for_seed_at_height(
        FixtureVariant::Normal,
        true,
        seed,
        native_vault,
        network,
        OrdinaryFixtureValues {
            ordinal: u8::try_from(ordinal).context("independent batch fixture ordinal")?,
            input_value: INPUT_VALUE,
            external_value,
            change_value,
            memo_text: &memo,
            fee_zat: None,
        },
        target_height,
    )
}

/// Builds an independent-bundle member as `build_independent_batch_item_for_seed_and_network`
/// does, but spending a synthetic note of `input_value`, with all but the payment and the fee
/// returning as change. Only tests of amounts near MAX_MONEY need it.
pub fn build_independent_batch_item_with_input_for_seed_and_network(
    seed: &[u8],
    ordinal: usize,
    network: vizor_vault_protocol::NetworkId,
    input_value: u64,
) -> Result<FixtureBuild> {
    let external_value = *INDEPENDENT_BATCH_EXTERNAL_VALUES
        .get(ordinal)
        .context("independent batch fixture ordinal")?;
    let change_value = input_value
        .checked_sub(external_value)
        .and_then(|value| value.checked_sub(FEE_VALUE))
        .context("independent batch fixture amount conservation")?;
    let memo = format!("Independent payment {}", ordinal + 1);
    build_for_seed_at_height(
        FixtureVariant::Normal,
        true,
        seed,
        true,
        network,
        OrdinaryFixtureValues {
            ordinal: u8::try_from(ordinal).context("independent batch fixture ordinal")?,
            input_value,
            external_value,
            change_value,
            memo_text: &memo,
            fee_zat: None,
        },
        synthetic_nu6_3_target_height(network)?,
    )
}

/// Builds the public maximum-cap software vector for the separate bounded
/// multiple-recipient profile. It does not alter the frozen ordinary fixture.
pub fn build_multiple_recipient_fixture() -> Result<MultipleRecipientFixtureBuild> {
    build_multiple_recipient_fixture_for_count(MULTIPLE_RECIPIENT_VALUES.len())
}

/// Builds a fresh synthetic PCZT for one supported recipient count.
pub fn build_multiple_recipient_fixture_for_count(
    recipient_count: usize,
) -> Result<MultipleRecipientFixtureBuild> {
    build_multiple_recipient_fixture_for_seed(&SYNTHETIC_SENDER_SEED, recipient_count)
}

/// Builds a fresh synthetic multiple-recipient PCZT for a supplied public
/// fixture seed. Production code never links this host-only crate.
pub fn build_multiple_recipient_fixture_for_seed(
    seed: &[u8],
    recipient_count: usize,
) -> Result<MultipleRecipientFixtureBuild> {
    build_multiple_recipient_fixture_for_seed_and_network(
        seed,
        recipient_count,
        true,
        vizor_vault_protocol::NetworkId::Testnet,
    )
}

/// Builds the canonical Orchard + transparent account shape used by the public native vault.
pub fn build_multiple_recipient_vault_fixture_for_seed(
    seed: &[u8],
    recipient_count: usize,
) -> Result<MultipleRecipientFixtureBuild> {
    build_multiple_recipient_vault_fixture_for_seed_and_network(
        seed,
        recipient_count,
        vizor_vault_protocol::NetworkId::Testnet,
    )
}

pub fn build_multiple_recipient_vault_fixture_for_seed_and_network(
    seed: &[u8],
    recipient_count: usize,
    network: vizor_vault_protocol::NetworkId,
) -> Result<MultipleRecipientFixtureBuild> {
    build_multiple_recipient_fixture_for_seed_and_network(seed, recipient_count, true, network)
}

/// Builds a fresh canonical-account multiple-recipient fixture in the standard NU7 era.
pub fn build_multiple_recipient_vault_nu7_fixture_for_seed_and_network(
    seed: &[u8],
    recipient_count: usize,
    network: vizor_vault_protocol::NetworkId,
) -> Result<MultipleRecipientFixtureBuild> {
    build_multiple_recipient_fixture_for_seed_and_network_at_height(
        seed,
        recipient_count,
        true,
        network,
        synthetic_nu7_target_height(network)?,
    )
}

/// Builds the multiple-recipient vault fixture in the synthetic NU8 era.
pub fn build_multiple_recipient_vault_nu8_fixture_for_seed_and_network(
    seed: &[u8],
    recipient_count: usize,
    network: vizor_vault_protocol::NetworkId,
) -> Result<MultipleRecipientFixtureBuild> {
    build_multiple_recipient_fixture_for_seed_and_network_at_height(
        seed,
        recipient_count,
        true,
        network,
        synthetic_nu8_target_height(network)?,
    )
}

/// What funds a [`build_vault_nu7_payment_signer_pczt`] payment.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PaymentFunding {
    /// One Ironwood note; the payment returns Ironwood change.
    IronwoodNote,
    /// One P2PKH coin at the account's first external key.
    TransparentCoin,
}

/// Who a [`build_vault_nu7_payment_signer_pczt`] payment pays.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PaymentRecipient {
    ExternalTransparent,
    /// The account's second external P2PKH address, with its derivation path.
    OwnTransparent,
    ExternalIronwood,
}

/// Builds the signer view of a canonical-account NU7 payment. It is not proved.
/// A transparent coin keeps Ironwood change when it pays another wallet and has
/// none when it pays the account's own address.
pub fn build_vault_nu7_payment_signer_pczt(
    network: vizor_vault_protocol::NetworkId,
    funding: PaymentFunding,
    recipient: PaymentRecipient,
) -> Result<Vec<u8>> {
    const INPUT: u64 = 1_000_000;
    const PAID: u64 = 100_000;
    let params = synthetic_schedule(network);
    let coin_type = params.network_type().coin_type();
    let target_height = synthetic_nu7_target_height(network)?;
    let account = zip32::AccountId::ZERO;
    let sender_sk =
        orchard::keys::SpendingKey::from_zip32_seed(&SYNTHETIC_VAULT_SEED, coin_type, account)
            .map_err(|_| anyhow::anyhow!("derive synthetic sender key"))?;
    let sender_fvk = orchard::keys::FullViewingKey::from(&sender_sk);
    let transparent_key =
        transparent::keys::AccountPrivKey::from_seed(&params, &SYNTHETIC_VAULT_SEED, account)
            .map_err(|error| anyhow::anyhow!("derive synthetic transparent key: {error:?}"))?
            .to_account_pubkey();
    let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(&SYNTHETIC_VAULT_SEED)
        .context("synthetic seed fingerprint")?
        .to_bytes();
    let own_key = |index: u32| -> Result<_> {
        let public_key = transparent_key
            .derive_address_pubkey(
                transparent::keys::TransparentKeyScope::EXTERNAL,
                transparent::keys::NonHardenedChildIndex::from_index(index)
                    .context("external address index")?,
            )
            .map_err(|error| anyhow::anyhow!("derive synthetic address key: {error:?}"))?;
        let derivation = transparent::pczt::Bip32Derivation::parse(
            fingerprint,
            vec![44 | 1 << 31, coin_type | 1 << 31, 1 << 31, 0, index],
        )
        .map_err(|error| anyhow::anyhow!("synthetic derivation path: {error:?}"))?;
        Ok((public_key, derivation))
    };
    let mut rng = StdRng::from_seed([0x7a; 32]);
    let note = match funding {
        PaymentFunding::IronwoodNote => {
            let version = orchard::bundle::BundleVersion::ironwood_v3();
            let mut builder = orchard::builder::Builder::new(
                orchard::builder::BundleType::DEFAULT,
                version,
                version.default_flags(),
                orchard::Anchor::empty_tree(),
            )
            .expect("the pinned Ironwood bundle configuration is valid");
            builder
                .add_output(
                    None,
                    sender_fvk.address_at(0u32, orchard::keys::Scope::External),
                    orchard::value::NoteValue::from_raw(INPUT),
                    Memo::Empty.encode().into_bytes(),
                )
                .context("build synthetic funding note")?;
            let (bundle, metadata) = builder
                .build::<i64>(&mut rng)?
                .context("synthetic funding bundle is non-empty")?;
            let action = &bundle.actions()[metadata.output_action_index(0).unwrap()];
            let domain = orchard::note_encryption::IronwoodDomain::for_action(action);
            let ivk = sender_fvk.to_ivk(orchard::keys::Scope::External);
            let (note, _, _) = try_note_decryption(&domain, &ivk.prepare(), action)
                .context("decrypt synthetic funding note")?;
            let cmx: orchard::note::ExtractedNoteCommitment = note.commitment().into();
            let leaf = MerkleHashOrchard::from_cmx(&cmx);
            let mut tree = ShardTree::<_, 32, 16>::new(
                MemoryShardStore::<MerkleHashOrchard, u32>::empty(),
                100,
            );
            tree.append(leaf, Retention::Marked)?;
            tree.checkpoint(target_height - 1)?;
            let path = tree
                .witness_at_checkpoint_depth(0.into(), 0)?
                .context("synthetic witness exists")?;
            Some((note, path.root(leaf).into(), path.into()))
        }
        PaymentFunding::TransparentCoin => None,
    };
    let pays_own_transparent = recipient == PaymentRecipient::OwnTransparent;
    // A coin that stays in the account's transparent addresses has no shielded part.
    let has_change = note.is_some() || !pays_own_transparent;
    let has_ironwood = has_change || recipient == PaymentRecipient::ExternalIronwood;
    let mut builder = Builder::new(
        params,
        target_height.into(),
        BuildConfig::Standard {
            sapling_anchor: None,
            orchard_anchor: None,
            ironwood_anchor: note
                .as_ref()
                .map(|(_, anchor, _)| *anchor)
                .or_else(|| has_ironwood.then(orchard::Anchor::empty_tree)),
            orchard_padding: BundlePadding::DEFAULT,
            ironwood_padding: BundlePadding::DEFAULT,
        },
    );
    // ZIP 317 for each shape: two Ironwood actions plus one transparent action,
    // or the grace minimum for a transparent-only payment.
    let fee = if has_ironwood { 15_000 } else { 10_000 };
    let paid = if has_change { PAID } else { INPUT - fee };
    match note {
        Some((note, _, path)) => builder
            .add_ironwood_spend::<zip317::FeeError>(sender_fvk.clone(), note, path)
            .map_err(|error| anyhow::anyhow!("add synthetic Ironwood spend: {error:?}"))?,
        None => {
            let (public_key, _) = own_key(0)?;
            let script =
                transparent::address::TransparentAddress::from_pubkey(&public_key).script();
            builder
                .add_transparent_p2pkh_input(
                    public_key,
                    transparent::bundle::OutPoint::new([0x5c; 32], 0),
                    transparent::bundle::TxOut::new(Zatoshis::const_from_u64(INPUT), script.into()),
                )
                .map_err(|error| anyhow::anyhow!("add synthetic coin: {error}"))?;
        }
    }
    let (own_output_key, own_output_derivation) = own_key(1)?;
    let transparent_recipient = match recipient {
        PaymentRecipient::ExternalTransparent => Some(
            transparent::address::TransparentAddress::PublicKeyHash([7; 20]),
        ),
        PaymentRecipient::OwnTransparent => Some(
            transparent::address::TransparentAddress::from_pubkey(&own_output_key),
        ),
        PaymentRecipient::ExternalIronwood => None,
    };
    let shielded_recipient = orchard::keys::FullViewingKey::from(
        &orchard::keys::SpendingKey::from_zip32_seed(&SYNTHETIC_RECIPIENT_SEED, coin_type, account)
            .map_err(|_| anyhow::anyhow!("derive synthetic recipient key"))?,
    )
    .address_at(0u32, orchard::keys::Scope::External);
    match &transparent_recipient {
        Some(address) => builder
            .add_transparent_output(address, Zatoshis::const_from_u64(paid))
            .map_err(|error| anyhow::anyhow!("add transparent output: {error:?}"))?,
        None => builder
            .add_ironwood_output::<zip317::FeeError>(
                Some(sender_fvk.to_ovk(orchard::keys::Scope::External)),
                shielded_recipient,
                Zatoshis::const_from_u64(paid),
                MemoBytes::empty(),
            )
            .map_err(|error| anyhow::anyhow!("add external Ironwood output: {error:?}"))?,
    }
    if has_change {
        builder
            .add_ironwood_output::<zip317::FeeError>(
                Some(sender_fvk.to_ovk(orchard::keys::Scope::Internal)),
                sender_fvk.address_at(1u32, orchard::keys::Scope::Internal),
                Zatoshis::const_from_u64(INPUT - paid - fee),
                MemoBytes::empty(),
            )
            .map_err(|error| anyhow::anyhow!("add Ironwood change output: {error:?}"))?;
    }
    let PcztResult {
        pczt_parts,
        ironwood_meta,
        ..
    } = builder
        .build_for_pczt(&mut rng, &zip317::FeeRule::standard())
        .map_err(|error| anyhow::anyhow!("build synthetic payment PCZT: {error:?}"))?;
    let created = Creator::build_from_parts(pczt_parts).context("create payment PCZT")?;
    let mut pczt = IoFinalizer::new(created)
        .finalize_io()
        .map_err(|error| anyhow::anyhow!("finalize payment IO: {error:?}"))?;
    if funding == PaymentFunding::TransparentCoin || transparent_recipient.is_some() {
        let (input_key, input_derivation) = own_key(0)?;
        let mut input_derivation = Some(input_derivation);
        let mut output_derivation = pays_own_transparent.then_some(own_output_derivation);
        pczt = Updater::new(pczt)
            .update_transparent_with(|mut bundle| {
                if funding == PaymentFunding::TransparentCoin {
                    bundle.update_input_with(0, |mut input| {
                        if let Some(derivation) = input_derivation.take() {
                            input.set_bip32_derivation(input_key.serialize(), derivation);
                        }
                        Ok(())
                    })?;
                }
                if let Some(address) = &transparent_recipient {
                    bundle.update_output_with(0, |mut output| {
                        if let Some(derivation) = output_derivation.take() {
                            output.set_bip32_derivation(own_output_key.serialize(), derivation);
                        }
                        output.set_user_address(
                            zcash_keys::address::Address::Transparent(*address).encode(&params),
                        );
                        Ok(())
                    })?;
                }
                Ok(())
            })
            .map_err(|error| anyhow::anyhow!("attach transparent metadata: {error:?}"))?
            .finish();
    }
    if recipient == PaymentRecipient::ExternalIronwood {
        let index = ironwood_meta
            .output_action_index(0)
            .context("external Ironwood output action index")?;
        let address = zcash_keys::address::UnifiedAddress::from_receivers(
            Some(shielded_recipient),
            None,
            None,
            None,
            None,
        )
        .expect("an Orchard receiver forms a unified address")
        .encode(&params);
        pczt = Updater::new(pczt)
            .update_ironwood_with(|mut updater| {
                updater.update_action_with(index, |mut action| {
                    action.set_output_user_address(address.clone());
                    Ok(())
                })
            })
            .map_err(|error| anyhow::anyhow!("attach recipient address: {error:?}"))?
            .finish();
    }
    zcash_client_backend::data_api::wallet::redact_pczt_for_signer(
        &pczt,
        zcash_client_backend::data_api::wallet::SignerView::Compact,
    )
    .serialize()
    .map_err(|error| anyhow::anyhow!("serialize payment signer PCZT: {error:?}"))
}

pub fn build_multiple_recipient_fixture_for_seed_and_network(
    seed: &[u8],
    recipient_count: usize,
    canonical_vault_account: bool,
    network: vizor_vault_protocol::NetworkId,
) -> Result<MultipleRecipientFixtureBuild> {
    build_multiple_recipient_fixture_for_seed_and_network_at_height(
        seed,
        recipient_count,
        canonical_vault_account,
        network,
        synthetic_nu6_3_target_height(network)?,
    )
}

fn build_multiple_recipient_fixture_for_seed_and_network_at_height(
    seed: &[u8],
    recipient_count: usize,
    canonical_vault_account: bool,
    network: vizor_vault_protocol::NetworkId,
    target_height: u32,
) -> Result<MultipleRecipientFixtureBuild> {
    ensure!(
        (2..=MULTIPLE_RECIPIENT_VALUES.len()).contains(&recipient_count),
        "multiple-recipient fixture count is outside the supported range"
    );
    let params = synthetic_schedule(network);
    let coin_type = params.network_type().coin_type();
    ensure!(
        coin_type
            == match network {
                vizor_vault_protocol::NetworkId::Mainnet => 133,
                vizor_vault_protocol::NetworkId::Testnet => 1,
            },
        "synthetic fixture coin type changed"
    );
    let account = zip32::AccountId::ZERO;
    let account_ufvk = if canonical_vault_account {
        canonical_vault_ufvk(&params.0, seed, account)?
    } else {
        zcash_keys::keys::UnifiedSpendingKey::from_seed(&params, seed, account)
            .map_err(|error| anyhow::anyhow!("derive synthetic sender key: {error:?}"))?
            .to_unified_full_viewing_key()
            .encode_revision(&params, zcash_address::unified::Revision::R0)?
    };
    let sender_sk = orchard::keys::SpendingKey::from_zip32_seed(seed, coin_type, account)
        .map_err(|_| anyhow::anyhow!("derive synthetic sender key"))?;
    let sender_fvk = orchard::keys::FullViewingKey::from(&sender_sk);
    let spending_ivk = sender_fvk.to_ivk(orchard::keys::Scope::External);
    let spending_address = sender_fvk.address_at(0u32, orchard::keys::Scope::External);
    let recipient_sk =
        orchard::keys::SpendingKey::from_zip32_seed(&SYNTHETIC_RECIPIENT_SEED, coin_type, account)
            .map_err(|_| anyhow::anyhow!("derive synthetic recipient key"))?;
    let recipient_fvk = orchard::keys::FullViewingKey::from(&recipient_sk);
    let recipient_count_u32 = u32::try_from(recipient_count).context("recipient count")?;
    let recipients = (0..recipient_count_u32)
        .map(|offset| {
            let receiver = recipient_fvk.address_at(7u32 + offset, orchard::keys::Scope::External);
            let encoded = zcash_keys::address::UnifiedAddress::from_receivers(
                Some(receiver),
                None,
                None,
                None,
                None,
            )
            .expect("an Orchard receiver forms a unified address")
            .encode(&params);
            (receiver, encoded)
        })
        .collect::<Vec<_>>();
    let change_recipient = sender_fvk.address_at(1u32, orchard::keys::Scope::Internal);
    let change_address = zcash_keys::address::UnifiedAddress::from_receivers(
        Some(change_recipient),
        None,
        None,
        None,
        None,
    )
    .expect("an Orchard receiver forms a unified address")
    .encode(&params);

    let mut note_rng = StdRng::from_seed([0x6d; 32]);
    let note = {
        let version = orchard::bundle::BundleVersion::ironwood_v3();
        let mut builder = orchard::builder::Builder::new(
            orchard::builder::BundleType::DEFAULT,
            version,
            version.default_flags(),
            orchard::Anchor::empty_tree(),
        )
        .expect("the pinned Ironwood bundle configuration is valid");
        builder
            .add_output(
                None,
                spending_address,
                orchard::value::NoteValue::from_raw(INPUT_VALUE),
                Memo::Empty.encode().into_bytes(),
            )
            .context("build synthetic multiple-recipient funding note")?;
        let (bundle, metadata) = builder
            .build::<i64>(&mut note_rng)?
            .context("synthetic funding bundle is non-empty")?;
        let action = &bundle.actions()[metadata.output_action_index(0).unwrap()];
        let domain = orchard::note_encryption::IronwoodDomain::for_action(action);
        let (note, _, _) = try_note_decryption(&domain, &spending_ivk.prepare(), action)
            .context("decrypt synthetic funding note")?;
        note
    };
    let (anchor, merkle_path) = {
        let cmx: orchard::note::ExtractedNoteCommitment = note.commitment().into();
        let leaf = MerkleHashOrchard::from_cmx(&cmx);
        let mut tree =
            ShardTree::<_, 32, 16>::new(MemoryShardStore::<MerkleHashOrchard, u32>::empty(), 100);
        tree.append(leaf, Retention::Marked)?;
        tree.checkpoint(target_height - 1)?;
        let path = tree
            .witness_at_checkpoint_depth(0.into(), 0)?
            .context("synthetic witness exists")?;
        (path.root(leaf).into(), path.into())
    };
    let mut builder = Builder::new(
        params,
        target_height.into(),
        BuildConfig::Standard {
            sapling_anchor: None,
            orchard_anchor: None,
            ironwood_anchor: Some(anchor),
            orchard_padding: BundlePadding::DEFAULT,
            ironwood_padding: BundlePadding::DEFAULT,
        },
    );
    builder
        .add_ironwood_spend::<zip317::FeeError>(sender_fvk.clone(), note, merkle_path)
        .map_err(|error| anyhow::anyhow!("add synthetic Ironwood spend: {error:?}"))?;
    let memo_payloads = [
        MemoBytes::from_bytes(b"Multiple recipient one")?,
        MemoBytes::empty(),
        MemoBytes::from_bytes(b"Multiple recipient three")?,
        MemoBytes::from_bytes(&[0xff, 0x01, 0x02, 0x03])?,
    ];
    let recipient_values = &MULTIPLE_RECIPIENT_VALUES[..recipient_count];
    for (((receiver, _), value), memo) in recipients.iter().zip(recipient_values).zip(memo_payloads)
    {
        builder
            .add_ironwood_output::<zip317::FeeError>(
                Some(sender_fvk.to_ovk(orchard::keys::Scope::External)),
                *receiver,
                Zatoshis::const_from_u64(*value),
                memo,
            )
            .map_err(|error| anyhow::anyhow!("add multiple-recipient output: {error:?}"))?;
    }
    let recipient_total = recipient_values.iter().try_fold(0u64, |total, value| {
        total
            .checked_add(*value)
            .context("recipient total overflow")
    })?;
    let expected_fee = u64::try_from(recipient_count + 1)
        .context("recipient action count")?
        .checked_mul(MULTIPLE_RECIPIENT_MARGINAL_FEE)
        .context("multiple-recipient fee overflow")?;
    let change_value = INPUT_VALUE
        .checked_sub(recipient_total)
        .and_then(|remainder| remainder.checked_sub(expected_fee))
        .context("multiple-recipient fixture exceeds its input")?;
    builder
        .add_ironwood_output::<zip317::FeeError>(
            Some(sender_fvk.to_ovk(orchard::keys::Scope::Internal)),
            change_recipient,
            Zatoshis::const_from_u64(change_value),
            MemoBytes::empty(),
        )
        .map_err(|error| anyhow::anyhow!("add multiple-recipient change: {error:?}"))?;
    let mut tx_rng = StdRng::from_seed([0x6e; 32]);
    let PcztResult {
        pczt_parts,
        ironwood_meta,
        ..
    } = builder
        .build_for_pczt(&mut tx_rng, &zip317::FeeRule::standard())
        .map_err(|error| anyhow::anyhow!("build multiple-recipient PCZT: {error:?}"))?;
    let expected_branch = BranchId::for_height(&params, target_height.into());
    ensure!(
        matches!(
            expected_branch,
            BranchId::Nu6_3 | BranchId::Nu7 | BranchId::Nu8
        ),
        "multiple-recipient target must select a supported consensus branch"
    );
    ensure!(
        pczt_parts.consensus_branch_id == expected_branch,
        "multiple-recipient fixture branch must match its target height"
    );
    let spend_index = ironwood_meta
        .spend_action_index(0)
        .context("real spend action index")?;
    let output_indices = (0..recipients.len())
        .map(|index| {
            ironwood_meta
                .output_action_index(index)
                .context("recipient output action index")
        })
        .collect::<Result<Vec<_>>>()?;
    let change_index = ironwood_meta
        .output_action_index(recipients.len())
        .context("change action index")?;
    let created =
        Creator::build_from_parts(pczt_parts).context("create multiple-recipient PCZT")?;
    let pczt = IoFinalizer::new(created)
        .finalize_io()
        .map_err(|error| anyhow::anyhow!("finalize multiple-recipient IO: {error:?}"))?;
    let pczt = Updater::new(pczt)
        .update_ironwood_with(|mut updater| {
            for (index, (_, address)) in output_indices.iter().zip(&recipients) {
                updater.update_action_with(*index, |mut action| {
                    action.set_output_user_address(address.clone());
                    Ok(())
                })?;
            }
            Ok(())
        })
        .map_err(|error| anyhow::anyhow!("attach recipient addresses: {error:?}"))?
        .finish();
    ensure!(
        pczt.ironwood().actions().len() == recipient_count + 1,
        "fixture action count must equal recipients plus change"
    );
    ensure!(
        *pczt.ironwood().value_sum() == (expected_fee, false),
        "multiple-recipient ZIP 317 fee changed"
    );
    let unsigned = pczt
        .ironwood()
        .actions()
        .iter()
        .enumerate()
        .filter(|(_, action)| action.spend().spend_auth_sig().is_none())
        .map(|(action_index, _)| ActionLocation {
            pool: Pool::Ironwood,
            action_index: action_index as u32,
        })
        .collect::<Vec<_>>();
    ensure!(
        unsigned
            == vec![ActionLocation {
                pool: Pool::Ironwood,
                action_index: spend_index as u32,
            }],
        "only the real spend may remain unsigned"
    );
    let base_pczt = pczt
        .clone()
        .serialize()
        .map_err(|error| anyhow::anyhow!("serialize multiple-recipient base PCZT: {error:?}"))?;
    let signer_pczt = zcash_client_backend::data_api::wallet::redact_pczt_for_signer(
        &pczt,
        zcash_client_backend::data_api::wallet::SignerView::Compact,
    )
    .serialize()
    .map_err(|error| anyhow::anyhow!("serialize multiple-recipient signer PCZT: {error:?}"))?;
    let effect_hash = txid_from_io_finalized_pczt(pczt)?;
    let proven_pczt = prove_pczt(&base_pczt)?;
    ensure!(
        change_index < recipient_count + 1,
        "change output must remain in the bounded bundle"
    );
    if recipient_count == MULTIPLE_RECIPIENT_VALUES.len() {
        ensure!(
            change_value == MULTIPLE_RECIPIENT_CHANGE_VALUE
                && expected_fee == MULTIPLE_RECIPIENT_FEE_VALUE,
            "maximum-cap public vector values changed"
        );
    }
    Ok(MultipleRecipientFixtureBuild {
        target_height,
        base_pczt,
        signer_pczt,
        proven_pczt,
        expected_signing_actions: unsigned,
        effect_hash: *effect_hash.as_ref(),
        recipient_addresses: recipients.into_iter().map(|(_, address)| address).collect(),
        change_address,
        account_ufvk,
    })
}

pub(crate) fn canonical_vault_ufvk(
    params: &Network,
    seed: &[u8],
    account: zip32::AccountId,
) -> Result<String> {
    use zcash_address::unified::{Encoding, Fvk, Revision, Ufvk, Uitem};

    let full = zcash_keys::keys::UnifiedSpendingKey::from_seed(params, seed, account)
        .map_err(|error| anyhow::anyhow!("derive synthetic Vault key: {error:?}"))?
        .to_unified_full_viewing_key();
    let orchard = full.orchard().context("synthetic Vault Orchard key")?;
    let transparent: [u8; 65] = full
        .p2pkh()
        .context("synthetic Vault transparent key")?
        .serialize()
        .try_into()
        .map_err(|_| anyhow::anyhow!("synthetic Vault transparent key length"))?;
    Ok(Ufvk::try_from_items(
        Revision::R0,
        vec![
            Fvk::Orchard(orchard.to_bytes()),
            Fvk::Sapling(
                full.sapling()
                    .context("synthetic Vault Sapling key")?
                    .to_bytes(),
            ),
            Fvk::P2pkh(transparent),
        ]
        .into_iter()
        .map(Uitem::Data)
        .collect(),
    )?
    .encode(&params.network_type()))
}

fn build_for_seed(
    variant: FixtureVariant,
    create_proof: bool,
    seed: &[u8],
    canonical_vault_account: bool,
    network: vizor_vault_protocol::NetworkId,
    values: OrdinaryFixtureValues<'_>,
) -> Result<FixtureBuild> {
    build_for_seed_at_height(
        variant,
        create_proof,
        seed,
        canonical_vault_account,
        network,
        values,
        synthetic_nu6_3_target_height(network)?,
    )
}

fn build_for_seed_at_height(
    variant: FixtureVariant,
    create_proof: bool,
    seed: &[u8],
    canonical_vault_account: bool,
    network: vizor_vault_protocol::NetworkId,
    values: OrdinaryFixtureValues<'_>,
    target_height: u32,
) -> Result<FixtureBuild> {
    let OrdinaryFixtureValues {
        ordinal,
        input_value,
        external_value,
        change_value,
        memo_text,
        fee_zat,
    } = values;
    let params = synthetic_schedule(network);
    let coin_type = params.network_type().coin_type();
    ensure!(
        coin_type
            == match network {
                vizor_vault_protocol::NetworkId::Mainnet => 133,
                vizor_vault_protocol::NetworkId::Testnet => 1,
            },
        "synthetic fixture coin type changed"
    );
    let account = zip32::AccountId::ZERO;
    let account_ufvk = if canonical_vault_account {
        canonical_vault_ufvk(&params.0, seed, account)?
    } else {
        zcash_keys::keys::UnifiedSpendingKey::from_seed(&params, seed, account)
            .map_err(|e| anyhow::anyhow!("derive synthetic unified spending key: {e:?}"))?
            .to_unified_full_viewing_key()
            .encode_revision(&params, zcash_address::unified::Revision::R0)?
    };

    let sender_sk = orchard::keys::SpendingKey::from_zip32_seed(seed, coin_type, account)
        .map_err(|e| anyhow::anyhow!("derive synthetic sender key: {e:?}"))?;
    let sender_fvk = orchard::keys::FullViewingKey::from(&sender_sk);
    let sender_address = sender_fvk.address_at(u32::from(ordinal), orchard::keys::Scope::External);
    let sender_address_encoded = zcash_keys::address::UnifiedAddress::from_receivers(
        Some(sender_address),
        None,
        None,
        None,
        None,
    )
    .expect("an Orchard receiver forms a unified address")
    .encode(&params);

    let recipient_sk =
        orchard::keys::SpendingKey::from_zip32_seed(&SYNTHETIC_RECIPIENT_SEED, coin_type, account)
            .map_err(|e| anyhow::anyhow!("derive synthetic recipient key: {e:?}"))?;
    let recipient_fvk = orchard::keys::FullViewingKey::from(&recipient_sk);
    let spending_fvk = if variant == FixtureVariant::NonownedInput {
        recipient_fvk.clone()
    } else {
        sender_fvk.clone()
    };
    let spending_ivk = spending_fvk.to_ivk(orchard::keys::Scope::External);
    let spending_address =
        spending_fvk.address_at(u32::from(ordinal), orchard::keys::Scope::External);
    let recipient =
        recipient_fvk.address_at(7 + u32::from(ordinal), orchard::keys::Scope::External);
    let recipient_address_encoded = zcash_keys::address::UnifiedAddress::from_receivers(
        Some(recipient),
        None,
        None,
        None,
        None,
    )
    .expect("an Orchard receiver forms a unified address")
    .encode(&params);
    let change_recipient = if variant == FixtureVariant::NonownedChange {
        recipient_fvk.address_at(1 + u32::from(ordinal), orchard::keys::Scope::Internal)
    } else {
        sender_fvk.address_at(1 + u32::from(ordinal), orchard::keys::Scope::Internal)
    };
    let change_address_encoded = zcash_keys::address::UnifiedAddress::from_receivers(
        Some(change_recipient),
        None,
        None,
        None,
        None,
    )
    .expect("an Orchard receiver forms a unified address")
    .encode(&params);
    ensure!(
        recipient != sender_address,
        "external recipient must be a distinct account"
    );

    let mut note_rng = StdRng::from_seed([0x4e_u8.wrapping_add(ordinal); 32]);
    let note = {
        let version = orchard::bundle::BundleVersion::ironwood_v3();
        let mut builder = orchard::builder::Builder::new(
            orchard::builder::BundleType::DEFAULT,
            version,
            version.default_flags(),
            orchard::Anchor::empty_tree(),
        )
        .expect("the pinned Ironwood bundle configuration is valid");
        builder
            .add_output(
                None,
                spending_address,
                orchard::value::NoteValue::from_raw(input_value),
                Memo::Empty.encode().into_bytes(),
            )
            .context("build synthetic funding note")?;
        let (bundle, metadata) = builder
            .build::<i64>(&mut note_rng)
            .context("build synthetic funding bundle")?
            .context("synthetic funding bundle is non-empty")?;
        let action = &bundle.actions()[metadata.output_action_index(0).unwrap()];
        let domain = orchard::note_encryption::IronwoodDomain::for_action(action);
        let (note, _, _) = try_note_decryption(&domain, &spending_ivk.prepare(), action)
            .context("decrypt synthetic funding note")?;
        ensure!(
            note.version() == orchard::note::NoteVersion::V3,
            "fixture input must be an Ironwood V3 note"
        );
        note
    };

    let (anchor, merkle_path) = {
        let cmx: orchard::note::ExtractedNoteCommitment = note.commitment().into();
        let leaf = MerkleHashOrchard::from_cmx(&cmx);
        let mut tree =
            ShardTree::<_, 32, 16>::new(MemoryShardStore::<MerkleHashOrchard, u32>::empty(), 100);
        tree.append(leaf, Retention::Marked)
            .context("append synthetic note commitment")?;
        tree.checkpoint(target_height - 1)
            .context("checkpoint synthetic Ironwood tree")?;
        let path = tree
            .witness_at_checkpoint_depth(0.into(), 0)
            .context("read synthetic witness")?
            .context("synthetic witness exists")?;
        (path.root(leaf).into(), path.into())
    };

    let mut builder = Builder::new(
        params,
        target_height.into(),
        BuildConfig::Standard {
            sapling_anchor: None,
            orchard_anchor: None,
            ironwood_anchor: Some(anchor),
            orchard_padding: BundlePadding::DEFAULT,
            ironwood_padding: BundlePadding::DEFAULT,
        },
    );
    builder
        .add_ironwood_spend::<zip317::FeeError>(spending_fvk.clone(), note, merkle_path)
        .map_err(|e| anyhow::anyhow!("add synthetic Ironwood spend: {e:?}"))?;
    builder
        .add_ironwood_output::<zip317::FeeError>(
            Some(sender_fvk.to_ovk(orchard::keys::Scope::External)),
            recipient,
            Zatoshis::const_from_u64(external_value),
            MemoBytes::from_bytes(&padded_text_memo(memo_text))
                .expect("synthetic memo has the required length"),
        )
        .map_err(|e| anyhow::anyhow!("add external Ironwood output: {e:?}"))?;
    builder
        .add_ironwood_output::<zip317::FeeError>(
            Some(sender_fvk.to_ovk(orchard::keys::Scope::Internal)),
            change_recipient,
            Zatoshis::const_from_u64(change_value),
            MemoBytes::empty(),
        )
        .map_err(|e| anyhow::anyhow!("add Ironwood change output: {e:?}"))?;

    let mut tx_rng = StdRng::from_seed([0x54_u8.wrapping_add(ordinal); 32]);
    let PcztResult {
        pczt_parts,
        ironwood_meta,
        ..
    } = if let Some(fee) = fee_zat {
        builder
            .build_for_pczt(
                &mut tx_rng,
                &zcash_primitives::transaction::fees::fixed::FeeRule::non_standard(
                    Zatoshis::from_u64(fee).context("synthetic fixture fee amount")?,
                ),
            )
            .map_err(|e| anyhow::anyhow!("build fixed-fee synthetic PCZT parts: {e:?}"))?
    } else {
        builder
            .build_for_pczt(&mut tx_rng, &zip317::FeeRule::standard())
            .map_err(|e| anyhow::anyhow!("build synthetic PCZT parts: {e:?}"))?
    };
    ensure!(
        pczt_parts.version == zcash_primitives::transaction::TxVersion::V6,
        "fixture must use transaction V6"
    );
    let expected_branch = BranchId::for_height(&params, target_height.into());
    ensure!(
        matches!(
            expected_branch,
            BranchId::Nu6_3 | BranchId::Nu7 | BranchId::Nu8
        ),
        "fixture target must select a supported consensus branch"
    );
    ensure!(
        pczt_parts.consensus_branch_id == expected_branch,
        "fixture branch must match its target height"
    );

    let spend_index = ironwood_meta
        .spend_action_index(0)
        .context("real Ironwood spend action index")?;
    let external_output_index = ironwood_meta
        .output_action_index(0)
        .context("external Ironwood output action index")?;
    let change_output_index = ironwood_meta
        .output_action_index(1)
        .context("change Ironwood output action index")?;
    let created = Creator::build_from_parts(pczt_parts).context("create base PCZT")?;
    let dummy_action_index = (0..created.ironwood().actions().len())
        .find(|index| *index != spend_index)
        .context("padded dummy action index")?;
    let dummy_spending_key = *created.ironwood().actions()[dummy_action_index]
        .spend()
        .dummy_sk()
        .as_ref()
        .context("padded action carries its dummy spending key before IO finalization")?;
    let pczt = IoFinalizer::new(created)
        .finalize_io()
        .map_err(|e| anyhow::anyhow!("finalize base PCZT IO: {e:?}"))?;
    let pczt = Updater::new(pczt)
        .update_ironwood_with(|mut updater| {
            updater.update_action_with(external_output_index, |mut action| {
                action.set_output_user_address(recipient_address_encoded.clone());
                Ok(())
            })?;
            if variant == FixtureVariant::NonownedChange {
                updater.update_action_with(change_output_index, |mut action| {
                    action.set_output_user_address(change_address_encoded.clone());
                    Ok(())
                })?;
            }
            Ok(())
        })
        .map_err(|e| anyhow::anyhow!("attach user-facing output addresses: {e:?}"))?
        .finish();
    ensure!(
        pczt.orchard().actions().is_empty(),
        "Orchard pool is excluded"
    );
    ensure!(
        pczt.ironwood().actions().len() == 2,
        "expected two padded Ironwood actions"
    );
    let unsigned = pczt
        .ironwood()
        .actions()
        .iter()
        .enumerate()
        .filter(|(_, action)| action.spend().spend_auth_sig().is_none())
        .map(|(action_index, _)| ActionLocation {
            pool: Pool::Ironwood,
            action_index: action_index as u32,
        })
        .collect::<Vec<_>>();
    ensure!(
        unsigned
            == vec![ActionLocation {
                pool: Pool::Ironwood,
                action_index: spend_index as u32,
            }],
        "IO finalization must preauthorize exactly the dummy spend"
    );

    let base_pczt = pczt
        .clone()
        .serialize()
        .map_err(|e| anyhow::anyhow!("serialize base PCZT: {e:?}"))?;
    let signer_pczt = zcash_client_backend::data_api::wallet::redact_pczt_for_signer(
        &pczt,
        zcash_client_backend::data_api::wallet::SignerView::Compact,
    )
    .serialize()
    .map_err(|e| anyhow::anyhow!("serialize compact signer PCZT: {e:?}"))?;
    let unsupported_batch_pczt =
        zcash_client_backend::data_api::wallet::redact_pczt_for_batch_signer(&pczt)
            .serialize()
            .map_err(|e| anyhow::anyhow!("serialize unsupported batch signer PCZT: {e:?}"))?;
    let effect_hash = txid_from_io_finalized_pczt(pczt.clone())?;

    let proven_pczt = if create_proof {
        prove_pczt(&base_pczt)?
    } else {
        Vec::new()
    };

    Ok(FixtureBuild {
        target_height,
        base_pczt,
        signer_pczt,
        unsupported_batch_pczt,
        proven_pczt,
        expected_signing_actions: unsigned,
        effect_hash: *effect_hash.as_ref(),
        sender_address: sender_address_encoded,
        recipient_address: recipient_address_encoded,
        change_address: change_address_encoded,
        account_ufvk,
        dummy_spending_key,
    })
}

/// Produces a fresh real Ironwood proof for an already IO-finalized fixture.
/// Proof bytes are randomized; callers compare committed effects, not proof bytes.
pub fn prove_pczt(base_pczt: &[u8]) -> Result<Vec<u8>> {
    let pczt = Pczt::parse(base_pczt)
        .map_err(|e| anyhow::anyhow!("parse base PCZT for proving: {e:?}"))?;
    Prover::new(pczt)
        .create_ironwood_proof(post_nu6_3_proving_key())
        .map_err(|e| anyhow::anyhow!("create real Ironwood proof: {e:?}"))?
        .finish()
        .serialize()
        .map_err(|e| anyhow::anyhow!("serialize proven PCZT: {e:?}"))
}

pub fn effect_hash(pczt_bytes: &[u8]) -> Result<[u8; 32]> {
    let pczt = Pczt::parse(pczt_bytes)
        .map_err(|e| anyhow::anyhow!("parse PCZT for effect hash: {e:?}"))?;
    Ok(*txid_from_io_finalized_pczt(pczt)?.as_ref())
}

fn padded_text_memo(text: &str) -> [u8; 512] {
    MemoBytes::from_bytes(text.as_bytes())
        .expect("synthetic text memo fits")
        .into_bytes()
}

fn post_nu6_3_proving_key() -> &'static orchard::circuit::ProvingKey {
    static KEY: OnceLock<orchard::circuit::ProvingKey> = OnceLock::new();
    KEY.get_or_init(|| {
        orchard::circuit::ProvingKey::build(orchard::circuit::OrchardCircuitVersion::PostNu6_3)
            .expect("PostNu6_3 is the supported proving circuit")
    })
}

pub(crate) fn txid_from_io_finalized_pczt(
    pczt: Pczt,
) -> std::result::Result<TxId, crate::finalization::HostVerificationError> {
    if pczt.global().inputs_modifiable()
        || pczt.global().outputs_modifiable()
        || pczt.global().shielded_modifiable()
    {
        return Err(crate::finalization::HostVerificationError::InvalidPczt(
            "PCZT IO is not finalized".to_string(),
        ));
    }
    let effects = pczt
        .into_effects()
        .map_err(|e| crate::finalization::HostVerificationError::InvalidPczt(format!("{e:?}")))?;
    let parts = effects.digest(TxIdDigester);
    Ok(to_txid(
        effects.version(),
        effects.consensus_branch_id(),
        &parts,
    ))
}

pub fn sha256(bytes: &[u8]) -> [u8; 32] {
    Sha256::digest(bytes).into()
}

pub fn signature_locations(signatures: &[SpendAuthSignature]) -> Result<Vec<ActionLocation>> {
    let mut locations = Vec::with_capacity(signatures.len());
    for signature in signatures {
        let pool = match signature.value_pool() {
            orchard::ValuePool::Orchard => Pool::Orchard,
            orchard::ValuePool::Ironwood => Pool::Ironwood,
        };
        let action_index = u32::try_from(signature.action_index())
            .context("signature action index exceeds u32")?;
        let location = ActionLocation { pool, action_index };
        if locations.contains(&location) {
            bail!("duplicate signature location {location:?}");
        }
        locations.push(location);
    }
    Ok(locations)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn synthetic_supported_era_builds_real_nu6_3_pczts_for_both_networks() {
        for network in [
            vizor_vault_protocol::NetworkId::Mainnet,
            vizor_vault_protocol::NetworkId::Testnet,
        ] {
            let fixture = build_for_seed(
                FixtureVariant::Normal,
                false,
                &SYNTHETIC_SENDER_SEED,
                true,
                network,
                OrdinaryFixtureValues {
                    ordinal: 0,
                    input_value: INPUT_VALUE,
                    external_value: EXTERNAL_VALUE,
                    change_value: CHANGE_VALUE,
                    memo_text: EXTERNAL_MEMO_TEXT,
                    fee_zat: None,
                },
            )
            .unwrap();
            let pczt = Pczt::parse(&fixture.signer_pczt).unwrap();
            assert_eq!(
                fixture.target_height,
                synthetic_nu6_3_target_height(network).unwrap()
            );
            assert_eq!(
                *pczt.global().consensus_branch_id(),
                u32::from(BranchId::Nu6_3)
            );
            assert_eq!(
                *pczt.global().expiry_height(),
                fixture.target_height + PRE_NU7_DEFAULT_TX_EXPIRY_DELTA
            );
            assert_eq!(*pczt.global().tx_version(), 6);
            assert_eq!(pczt.ironwood().actions().len(), 2);
        }
    }

    #[test]
    fn explicit_height_seam_uses_the_synthetic_schedule_for_both_networks() {
        for (network, params) in [
            (
                vizor_vault_protocol::NetworkId::Mainnet,
                Network::MainNetwork,
            ),
            (
                vizor_vault_protocol::NetworkId::Testnet,
                Network::TestNetwork,
            ),
        ] {
            let expected = if params
                .activation_height(NetworkUpgrade::Nu8)
                .is_some_and(|activation| u32::from(activation) <= ORIGINAL_POST_NU7_TARGET_HEIGHT)
            {
                BranchId::Nu8
            } else {
                BranchId::Nu7
            };
            assert_eq!(
                BranchId::for_height(&params, ORIGINAL_POST_NU7_TARGET_HEIGHT.into()),
                expected
            );
            let synthetic_branch = BranchId::for_height(
                &synthetic_schedule(network),
                ORIGINAL_POST_NU7_TARGET_HEIGHT.into(),
            );
            assert_eq!(synthetic_branch, BranchId::Nu7);
            let fixture = build_for_seed_at_height(
                FixtureVariant::Normal,
                false,
                &SYNTHETIC_SENDER_SEED,
                true,
                network,
                OrdinaryFixtureValues {
                    ordinal: 0,
                    input_value: INPUT_VALUE,
                    external_value: EXTERNAL_VALUE,
                    change_value: CHANGE_VALUE,
                    memo_text: EXTERNAL_MEMO_TEXT,
                    fee_zat: None,
                },
                ORIGINAL_POST_NU7_TARGET_HEIGHT,
            )
            .unwrap();
            let pczt = Pczt::parse(&fixture.signer_pczt).unwrap();
            assert_eq!(fixture.target_height, ORIGINAL_POST_NU7_TARGET_HEIGHT);
            assert_eq!(
                *pczt.global().consensus_branch_id(),
                u32::from(synthetic_branch)
            );
        }
    }

    #[test]
    fn real_fixture_has_required_ordinary_send_shape() {
        let fixture = build_fixture().unwrap();
        let base = Pczt::parse(&fixture.base_pczt).unwrap();
        let signer = Pczt::parse(&fixture.signer_pczt).unwrap();
        let proven = Pczt::parse(&fixture.proven_pczt).unwrap();

        assert_eq!(*base.global().tx_version(), 6);
        assert_eq!(base.ironwood().actions().len(), 2);
        assert_eq!(fixture.expected_signing_actions.len(), 1);
        assert!(signer.ironwood().anchor().is_none());
        assert!(pczt::roles::signer::Signer::new(signer.clone()).is_ok());
        assert!(
            signer
                .ironwood()
                .actions()
                .iter()
                .any(|action| action.spend().spend_auth_sig().is_some())
        );
        assert!(proven.ironwood().zkproof().is_some());
    }

    #[test]
    fn signature_location_extraction_rejects_duplicates() {
        let fixture = build_fixture().unwrap();
        let base = Pczt::parse(&fixture.base_pczt).unwrap();
        let index = fixture.expected_signing_actions[0].action_index as usize;
        let signature =
            SpendAuthSignature::from_parts(orchard::ValuePool::Ironwood, index, [0; 64]);
        assert!(signature_locations(&[signature.clone(), signature]).is_err());
        assert_eq!(
            signature_locations(&[SpendAuthSignature::from_parts(
                orchard::ValuePool::Ironwood,
                index,
                [0; 64],
            )])
            .unwrap(),
            fixture.expected_signing_actions
        );
        assert_eq!(base.ironwood().actions().len(), 2);
    }
}
