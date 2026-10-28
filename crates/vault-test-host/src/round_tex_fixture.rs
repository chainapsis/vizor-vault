//! Shared two-step TEX producer used by protocol-v1 signing rounds.

use std::{collections::BTreeMap, convert::Infallible};

use anyhow::{Context, Result, ensure};
use incrementalmerkletree::Retention;
use nonempty::NonEmpty;
use orchard::tree::MerkleHashOrchard;
use pczt::roles::{
    creator::Creator, io_finalizer::IoFinalizer, redactor::Redactor, updater::Updater,
};
use rand::{SeedableRng, rngs::StdRng};
use secrecy::ExposeSecret;
use serde::{Deserialize, Serialize};
use shardtree::{ShardTree, store::memory::MemoryShardStore};
use transparent::{
    address::TransparentAddress,
    bundle::{OutPoint, TxOut},
    keys::TransparentKeyScope,
};
use zcash_client_backend::{
    data_api::{
        Account, AccountBirthday, AccountPurpose, MaxSpendMode, WalletRead, WalletWrite,
        testing::{
            AddressType, IronwoodFvk, TestBuilder, orchard::OrchardPoolTester, pool::dsl::TestDsl,
        },
        wallet::{
            ConfirmationsPolicy, input_selection::LockedInputPolicy, propose_send_max_transfer,
        },
    },
    fees::StandardFeeRule,
    proposal::{Proposal, Step, StepOutputIndex},
    wallet::{OvkPolicy, WalletTransparentOutput},
};
use zcash_client_sqlite::testing::{BlockCache, db::TestDbFactory};
use zcash_keys::address::Address;
use zcash_keys::keys::UnifiedSpendingKey;
use zcash_note_encryption::try_note_decryption;
use zcash_primitives::{
    block::BlockHash,
    transaction::{
        TxVersion,
        builder::{
            BuildConfig, Builder, BundlePadding, PRE_NU7_DEFAULT_TX_EXPIRY_DELTA, PcztResult,
            default_tx_expiry_delta,
        },
        fees::zip317,
        txid::{TxIdDigester, to_txid},
    },
};
use zcash_protocol::consensus::{Network, NetworkConstants, Parameters};
use zcash_protocol::{
    ShieldedPool,
    consensus::BlockHeight,
    local_consensus::LocalNetwork,
    memo::{Memo, MemoBytes},
    value::Zatoshis,
};

use transparent::keys::AccountPrivKey;
use vault_core::{
    AccountContext,
    spend_v2::{SignatureLocationV2, SpendPolicyV2, SpendScopeV2, validate_spend_v2},
    transparent_inputs::{
        TransparentAccountContext, TransparentOutputClassification, classify_transparent_outputs,
        validate_transparent_inputs,
    },
};
use vault_protocol::{
    NetworkId, RequestId, SigningRequest,
};

pub const LINKED_TEX_INPUT_VALUE: u64 = 100_000;
/// Transparent value that lets the negative-balance funding fixture create
/// more shielded change than its one owned Ironwood spend.
pub const NEGATIVE_FUNDING_TRANSPARENT_VALUE: u64 = 50_000;

#[derive(Clone, Copy)]
enum RoundTexFixtureEra {
    Nu6_3,
    Nu7,
}
fn round_tex_regtest_network(era: RoundTexFixtureEra) -> LocalNetwork {
    let activation = BlockHeight::from_u32(100_000);
    LocalNetwork {
        nu6: Some(activation),
        nu6_1: Some(activation),
        nu6_2: Some(activation),
        nu6_3: Some(activation),
        nu7: matches!(era, RoundTexFixtureEra::Nu7).then_some(activation),
        ..TestBuilder::<(), ()>::DEFAULT_NETWORK
    }
}

fn round_tex_expiry(
    profile_network: NetworkId,
    era: RoundTexFixtureEra,
    proposal_target: BlockHeight,
) -> Result<BlockHeight> {
    match era {
        RoundTexFixtureEra::Nu6_3 => Ok(proposal_target + PRE_NU7_DEFAULT_TX_EXPIRY_DELTA),
        RoundTexFixtureEra::Nu7 => {
            // The SDK proposal is deliberately produced on LocalNetwork (Regtest). Use a
            // profile-network height only for the nonzero expiry accepted by the Vault's exact
            // Mainnet/Testnet policy; this does not claim a standard-network chain fixture.
            let params = match profile_network {
                NetworkId::Mainnet => Network::MainNetwork,
                NetworkId::Testnet => Network::TestNetwork,
            };
            let target = BlockHeight::from_u32(crate::fixture::synthetic_nu7_target_height(
                profile_network,
            )?);
            Ok(target + default_tx_expiry_delta(&params, target))
        }
    }
}

fn account_contexts_for_seed(
    network: NetworkId,
    seed: &[u8],
) -> Result<(AccountContext, TransparentAccountContext)> {
    let account = AccountContext::from_synthetic_seed(network, seed)
        .map_err(|error| anyhow::anyhow!("derive owned ordinary account: {error}"))?;
    let params = match network {
        NetworkId::Mainnet => Network::MainNetwork,
        NetworkId::Testnet => Network::TestNetwork,
    };
    let tpriv = AccountPrivKey::from_seed(&params, seed, zip32::AccountId::ZERO)
        .map_err(|error| anyhow::anyhow!("derive owned transparent account: {error:?}"))?;
    let fingerprint =
        zip32::fingerprint::SeedFingerprint::from_seed(seed).context("owned seed fingerprint")?;
    let transparent = TransparentAccountContext::new(
        &account,
        0,
        fingerprint.to_bytes(),
        tpriv
            .to_account_pubkey()
            .serialize()
            .try_into()
            .map_err(|_| anyhow::anyhow!("owned transparent public key length"))?,
    )?;
    Ok((account, transparent))
}

fn ensure_single_transparent_input_derivation_map_is_empty(pczt: &pczt::Pczt) -> Result<()> {
    ensure!(
        pczt.transparent().inputs().len() == 1,
        "caller-seed producer payment must contain exactly one transparent input"
    );
    let original = pczt
        .clone()
        .serialize()
        .map_err(|error| anyhow::anyhow!("serialize original caller-seed payment: {error:?}"))?;
    let cleared = Redactor::new(pczt.clone())
        .redact_transparent_with(|mut bundle| {
            bundle.redact_input(0, |mut input| input.clear_bip32_derivation());
        })
        .finish()
        .serialize()
        .map_err(|error| anyhow::anyhow!("serialize redacted caller-seed payment: {error:?}"))?;
    ensure!(
        original == cleared,
        "caller-seed producer payment derivation map must start empty"
    );
    Ok(())
}

#[derive(Deserialize, Serialize)]
struct GlobalWire {
    tx_version: u32,
    version_group_id: u32,
    consensus_branch_id: u32,
    fallback_lock_time: Option<u32>,
    expiry_height: u32,
    coin_type: u32,
    tx_modifiable: u8,
    proprietary: BTreeMap<String, Vec<u8>>,
}

#[derive(Clone, Debug)]
pub struct RoundTexFixtureBuild {
    pub seed: Vec<u8>,
    pub funding_pczt: Vec<u8>,
    pub payment_pczt: Vec<u8>,
    pub expiry_height: u32,
    pub ephemeral_output_index: u32,
    pub ephemeral_index: u32,
    pub ephemeral_pubkey: [u8; 33],
    pub tex_address: String,
}

/// A real two-step fixture whose transparent dependency belongs to the exact
/// caller-provided account-zero seed on the selected network.
#[derive(Clone, Debug)]
pub struct OwnedLinkedFixtureBuild {
    pub seed: Vec<u8>,
    pub funding_pczt: Vec<u8>,
    pub payment_pczt: Vec<u8>,
    pub stripped_parent_pczt: Vec<u8>,
    pub stripped_child_pczt: Vec<u8>,
    pub expiry_height: u32,
    pub ephemeral_output_index: u32,
    pub payment_input_index: u32,
    pub ephemeral_value_zat: u64,
    pub ephemeral_index: u32,
    pub ephemeral_pubkey: [u8; 33],
    pub funding_effect_hash: [u8; 32],
    pub payment_effect_hash: [u8; 32],
    pub funding_signature_locations: Vec<SignatureLocationV2>,
    pub payment_signature_locations: Vec<SignatureLocationV2>,
}

#[derive(Clone, Copy)]
enum FixtureAccount<'a> {
    Historical,
    CallerSeed(&'a [u8]),
}

struct RoundTexFixtureParts {
    profile_network: NetworkId,
    seed: Vec<u8>,
    funding: pczt::Pczt,
    payment: pczt::Pczt,
    original_funding_effect: [u8; 32],
    original_payment_effect: [u8; 32],
    expiry: BlockHeight,
    output_index: usize,
    ephemeral_index: u32,
    ephemeral_pubkey: [u8; 33],
    tex_address: String,
}

fn singleton_proposal<F, N>(source: &Proposal<F, N>, step: Step<N>) -> Result<Proposal<F, N>>
where
    F: zcash_primitives::transaction::fees::FeeRule + Clone,
    N: Clone,
{
    Proposal::multi_step(
        source.fee_rule().clone(),
        source.min_target_height(),
        source.confirmations_policy(),
        NonEmpty::singleton(step),
    )
    .map(|proposal| proposal.with_proposed_version(source.proposed_version()))
    .context("build singleton TEX proposal")
}

fn set_v2_pczt_coin_type(bytes: Vec<u8>, coin_type: u32) -> Result<Vec<u8>> {
    ensure!(bytes.len() >= 8, "PCZT header length");
    ensure!(&bytes[..4] == b"PCZT", "PCZT magic");
    ensure!(u32::from_le_bytes(bytes[4..8].try_into()?) == 2, "PCZT v2");
    let (mut global, bundles) =
        postcard::take_from_bytes::<GlobalWire>(&bytes[8..]).context("decode PCZT v2 global")?;
    global.coin_type = coin_type;
    let mut updated =
        postcard::to_extend(&global, bytes[..8].to_vec()).context("encode PCZT v2 global")?;
    updated.extend_from_slice(bundles);
    pczt::Pczt::parse(&updated)
        .map_err(|error| anyhow::anyhow!("parse updated PCZT v2: {error:?}"))?;
    Ok(updated)
}

/// Produces an actual reserved two-step proposal and both original PCZTs.
pub fn build_round_tex_fixture() -> Result<RoundTexFixtureBuild> {
    build_round_tex_fixture_for_network(NetworkId::Testnet)
}

/// Produces an actual reserved two-step proposal and original PCZTs for `profile_network`.
pub fn build_round_tex_fixture_for_network(
    profile_network: NetworkId,
) -> Result<RoundTexFixtureBuild> {
    build_round_tex_fixture_inner(
        profile_network,
        FixtureAccount::Historical,
        RoundTexFixtureEra::Nu6_3,
    )
}

/// Produces a fresh NU7 linked-TEX pair through the real SDK proposal builder.
///
/// The backing SDK network is a synthetic Regtest schedule. `profile_network` selects the
/// account metadata and the exact-policy-compatible nonzero expiry, not a Mainnet/Testnet chain.
pub fn build_round_tex_nu7_fixture_for_network(
    profile_network: NetworkId,
) -> Result<RoundTexFixtureBuild> {
    build_round_tex_fixture_inner(
        profile_network,
        FixtureAccount::Historical,
        RoundTexFixtureEra::Nu7,
    )
}

fn build_round_tex_fixture_inner(
    profile_network: NetworkId,
    account_source: FixtureAccount<'_>,
    era: RoundTexFixtureEra,
) -> Result<RoundTexFixtureBuild> {
    let mut state = TestDsl::from(
        TestBuilder::new()
            .with_network(round_tex_regtest_network(era))
            .with_data_store_factory(TestDbFactory::default())
            .with_block_cache(BlockCache::new())
            .with_account_from_sapling_activation(BlockHash([0; 32])),
    )
    .build::<OrchardPoolTester>();

    let seed = match account_source {
        FixtureAccount::CallerSeed(seed) => seed.to_vec(),
        FixtureAccount::Historical if profile_network == NetworkId::Mainnet => {
            crate::fixture::SYNTHETIC_VAULT_SEED.to_vec()
        }
        FixtureAccount::Historical => state
            .test_seed()
            .context("fixture seed")?
            .expose_secret()
            .clone(),
    };
    let use_initial_test_account = matches!(account_source, FixtureAccount::Historical)
        && profile_network == NetworkId::Testnet;
    let (account_id, account_ufvk) = if use_initial_test_account {
        let account = state.get_account();
        (
            account.id(),
            account.ufvk().context("fixture account UFVK")?.clone(),
        )
    } else {
        let params = match profile_network {
            NetworkId::Mainnet => Network::MainNetwork,
            NetworkId::Testnet => Network::TestNetwork,
        };
        let usk = UnifiedSpendingKey::from_seed(&params, &seed, zip32::AccountId::ZERO)
            .map_err(|error| anyhow::anyhow!("derive selected fixture account: {error:?}"))?;
        let ufvk = usk.to_unified_full_viewing_key();
        let birthday =
            AccountBirthday::from_sapling_activation(state.network(), BlockHash([0; 32]));
        let label = if matches!(account_source, FixtureAccount::Historical) {
            "mainnet linked TEX fixture"
        } else {
            "selected linked TEX fixture"
        };
        let account = state
            .wallet_mut()
            .import_account_ufvk(
                label,
                &ufvk,
                &birthday,
                AccountPurpose::Spending { derivation: None },
                None,
            )
            .map_err(|error| anyhow::anyhow!("import selected fixture account: {error:?}"))?;
        (account.id(), ufvk)
    };
    let ironwood_fvk = IronwoodFvk(
        account_ufvk
            .orchard()
            .context("fixture Orchard account")?
            .clone(),
    );
    let (funding_height, _, _) = state.generate_next_block(
        &ironwood_fvk,
        AddressType::DefaultExternal,
        Zatoshis::const_from_u64(LINKED_TEX_INPUT_VALUE),
    );
    state.scan_cached_blocks(funding_height, 1);
    state.add_empty_blocks(10);
    let tex = Address::Tex([4; 20]);
    let destination = tex.to_zcash_address(state.network());
    let network = *state.network();
    let proposal = propose_send_max_transfer::<_, _, _, Infallible>(
        state.wallet_mut(),
        &network,
        account_id,
        &[ShieldedPool::Ironwood],
        &StandardFeeRule::Zip317,
        destination,
        None,
        MaxSpendMode::Everything,
        ConfirmationsPolicy::MIN,
        &LockedInputPolicy::Exclude,
        None,
    )
    .map_err(|error| anyhow::anyhow!("propose exact two-step TEX transfer: {error:?}"))?
    .with_proposed_version(Some(TxVersion::V6));
    ensure!(proposal.steps().len() == 2, "TEX proposal is not two-step");
    ensure!(
        proposal.proposed_version() == Some(TxVersion::V6),
        "TEX proposal is not v6"
    );

    let expiry = round_tex_expiry(
        profile_network,
        era,
        BlockHeight::from(proposal.min_target_height()),
    )?;
    let first_step = proposal.steps().first().clone();
    let first_proposal = singleton_proposal(&proposal, first_step.clone())?;
    let first_pczt = zcash_client_backend::data_api::wallet::create_pczt_from_proposal::<
        _,
        _,
        Infallible,
        _,
        Infallible,
        _,
    >(
        state.wallet_mut(),
        &network,
        account_id,
        OvkPolicy::Sender,
        &first_proposal,
        Some(expiry),
        BundlePadding::DEFAULT,
    )
    .map_err(|error| anyhow::anyhow!("create funding PCZT: {error:?}"))?;

    let second_source = proposal.steps().last();
    ensure!(
        second_source.prior_step_inputs().len() == 1,
        "TEX payment dependency count"
    );
    let prior = second_source.prior_step_inputs()[0];
    ensure!(prior.step_index() == 0, "TEX payment dependency step");
    let expected_value = match prior.output_index() {
        StepOutputIndex::Change(index) => first_step
            .balance()
            .proposed_change()
            .get(index)
            .filter(|change| change.is_ephemeral())
            .map(|change| change.value())
            .context("TEX proposal ephemeral change")?,
        StepOutputIndex::Payment(_) => anyhow::bail!("TEX dependency targets a payment"),
    };
    let first_effects = first_pczt
        .clone()
        .into_effects()
        .map_err(|error| anyhow::anyhow!("funding effects: {error:?}"))?;
    let txid_parts = first_effects.digest(TxIdDigester);
    let txid = to_txid(
        first_effects.version(),
        first_effects.consensus_branch_id(),
        &txid_parts,
    );
    let outputs = &first_effects
        .transparent_bundle()
        .context("funding transparent bundle")?
        .vout;

    let mut matched = None;
    for (index, output) in outputs.iter().enumerate() {
        if output.value() != expected_value {
            continue;
        }
        let Some(address) = output.recipient_address() else {
            continue;
        };
        let Some(metadata) = state
            .wallet()
            .get_transparent_address_metadata(account_id, &address)
            .context("read ephemeral address metadata")?
        else {
            continue;
        };
        if metadata.source().scope() == Some(TransparentKeyScope::EPHEMERAL) {
            ensure!(matched.is_none(), "ambiguous ephemeral output");
            matched = Some((index, output.clone(), address, metadata));
        }
    }
    let (output_index, txout, address, metadata) = matched.context("ephemeral output")?;
    let ephemeral_index = metadata
        .source()
        .address_index()
        .context("ephemeral address index")?;
    let tpub = account_ufvk
        .transparent()
        .context("transparent account pubkey")?;
    let ephemeral_pubkey = tpub
        .derive_address_pubkey(TransparentKeyScope::EPHEMERAL, ephemeral_index)
        .map_err(|error| anyhow::anyhow!("derive ephemeral pubkey: {error:?}"))?
        .serialize();
    let explicit_input = WalletTransparentOutput::from_parts(
        OutPoint::new(*txid.as_ref(), u32::try_from(output_index)?),
        txout,
        None,
        Some(()),
        Some(TransparentKeyScope::EPHEMERAL),
        None,
    )
    .context("construct exact ephemeral input")?;
    let second_step = Step::from_parts(
        &[],
        second_source.transaction_request().clone(),
        second_source.payment_pools().clone(),
        vec![explicit_input],
        second_source.shielded_inputs().cloned(),
        second_source.anchor_height(),
        vec![],
        second_source.balance().clone(),
        second_source.is_shielding(),
        true,
    )
    .context("construct exact payment step")?;
    let second_proposal = singleton_proposal(&proposal, second_step)?;
    let second_pczt = zcash_client_backend::data_api::wallet::create_pczt_from_proposal::<
        _,
        _,
        Infallible,
        _,
        Infallible,
        _,
    >(
        state.wallet_mut(),
        &network,
        account_id,
        OvkPolicy::Sender,
        &second_proposal,
        Some(expiry),
        BundlePadding::DEFAULT,
    )
    .map_err(|error| anyhow::anyhow!("create payment PCZT: {error:?}"))?;
    // The wallet test harness uses a regtest consensus wrapper. Update only the
    // recipient's presentation metadata for the selected signing profile; its
    // script and effects remain the original proposal's exact values.
    let presentation_network = match profile_network {
        NetworkId::Mainnet => Network::MainNetwork,
        NetworkId::Testnet => Network::TestNetwork,
    };
    let tex_address = Address::Tex([4; 20])
        .to_zcash_address(&presentation_network)
        .encode();
    let mut second_pczt = Updater::new(second_pczt)
        .update_transparent_with(|mut bundle| {
            bundle.update_output_with(0, |mut output| {
                output.set_user_address(tex_address.clone());
                Ok(())
            })
        })
        .map_err(|error| anyhow::anyhow!("set TEX metadata: {error:?}"))?
        .finish();
    let original_funding_effect = crate::fixture::effect_hash(
        &first_pczt
            .clone()
            .serialize()
            .map_err(|error| anyhow::anyhow!("serialize original funding: {error:?}"))?,
    )?;
    let original_payment_effect = crate::fixture::effect_hash(
        &second_pczt
            .clone()
            .serialize()
            .map_err(|error| anyhow::anyhow!("serialize original payment: {error:?}"))?,
    )?;
    if matches!(account_source, FixtureAccount::CallerSeed(_)) {
        // Caller-seed accounts are imported without SDK account-derivation
        // metadata. Assert the pinned producer's exact empty source maps before
        // normalizing them to the one canonical ephemeral derivation. This
        // fails closed if the SDK starts supplying a stale or foreign entry.
        let (_, source_transparent) = account_contexts_for_seed(profile_network, &seed)?;
        let source_outputs =
            classify_transparent_outputs(profile_network, &first_pczt, &source_transparent, 64)?;
        ensure!(
            matches!(
                source_outputs[output_index].classification,
                TransparentOutputClassification::External
            ),
            "caller-seed producer funding derivation map must start empty"
        );
        ensure_single_transparent_input_derivation_map_is_empty(&second_pczt)?;
        ensure!(
            matches!(
                validate_transparent_inputs(profile_network, &second_pczt, &source_transparent, 64,),
                Err(vault_core::transparent_inputs::TransparentInputError::DerivationCount(0))
            ),
            "caller-seed producer payment input 0 must fail ownership validation before its canonical derivation is attached"
        );
        let seed_fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(&seed)
            .context("owned fixture seed fingerprint")?;
        let coin_type = presentation_network.network_type().coin_type();
        let derivation = || {
            transparent::pczt::Bip32Derivation::parse(
                seed_fingerprint.to_bytes(),
                vec![
                    44 | 1 << 31,
                    coin_type | 1 << 31,
                    1 << 31,
                    2,
                    ephemeral_index.index(),
                ],
            )
            .map_err(|error| anyhow::anyhow!("owned ephemeral derivation: {error:?}"))
        };
        let funding_derivation = derivation()?;
        let payment_derivation = derivation()?;
        let ephemeral_address = Address::Transparent(address)
            .to_zcash_address(&presentation_network)
            .encode();
        let first_pczt = Redactor::new(first_pczt)
            .redact_transparent_with(|mut bundle| {
                bundle.redact_output(output_index, |mut output| output.clear_bip32_derivation());
            })
            .finish();
        let first_pczt = Updater::new(first_pczt)
            .update_transparent_with(|mut bundle| {
                bundle.update_output_with(output_index, |mut output| {
                    output.set_bip32_derivation(ephemeral_pubkey, funding_derivation);
                    output.set_user_address(ephemeral_address);
                    Ok(())
                })
            })
            .map_err(|error| anyhow::anyhow!("set funding derivation: {error:?}"))?
            .finish();
        second_pczt = Redactor::new(second_pczt)
            .redact_transparent_with(|mut bundle| {
                bundle.redact_input(0, |mut input| input.clear_bip32_derivation());
            })
            .finish();
        second_pczt = Updater::new(second_pczt)
            .update_transparent_with(|mut bundle| {
                bundle.update_input_with(0, |mut input| {
                    input.set_bip32_derivation(ephemeral_pubkey, payment_derivation);
                    Ok(())
                })
            })
            .map_err(|error| anyhow::anyhow!("set payment derivation: {error:?}"))?
            .finish();
        return finish_round_tex_fixture(RoundTexFixtureParts {
            profile_network,
            seed,
            funding: first_pczt,
            payment: second_pczt,
            original_funding_effect,
            original_payment_effect,
            expiry,
            output_index,
            ephemeral_index: ephemeral_index.index(),
            ephemeral_pubkey,
            tex_address,
        });
    } else if profile_network == NetworkId::Mainnet {
        let seed_fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(&seed)
            .context("mainnet fixture seed fingerprint")?;
        let derivation = transparent::pczt::Bip32Derivation::parse(
            seed_fingerprint.to_bytes(),
            vec![
                44 | 1 << 31,
                133 | 1 << 31,
                1 << 31,
                2,
                ephemeral_index.index(),
            ],
        )
        .map_err(|error| anyhow::anyhow!("mainnet ephemeral derivation: {error:?}"))?;
        second_pczt = Updater::new(second_pczt)
            .update_transparent_with(|mut bundle| {
                bundle.update_input_with(0, |mut input| {
                    input.set_bip32_derivation(ephemeral_pubkey, derivation);
                    Ok(())
                })
            })
            .map_err(|error| anyhow::anyhow!("set mainnet TEX derivation: {error:?}"))?
            .finish();
    }
    let inputs = second_pczt.transparent().inputs();
    ensure!(inputs.len() == 1, "payment transparent input count");
    ensure!(
        inputs[0].prevout_txid() == txid.as_ref(),
        "payment prevout txid"
    );
    ensure!(
        *inputs[0].prevout_index() == u32::try_from(output_index)?,
        "payment prevout index"
    );
    finish_round_tex_fixture(RoundTexFixtureParts {
        profile_network,
        seed,
        funding: first_pczt,
        payment: second_pczt,
        original_funding_effect,
        original_payment_effect,
        expiry,
        output_index,
        ephemeral_index: ephemeral_index.index(),
        ephemeral_pubkey,
        tex_address,
    })
}

fn finish_round_tex_fixture(parts: RoundTexFixtureParts) -> Result<RoundTexFixtureBuild> {
    let funding_pczt = parts
        .funding
        .serialize()
        .map_err(|error| anyhow::anyhow!("serialize funding PCZT: {error:?}"))?;
    let payment_pczt = parts
        .payment
        .serialize()
        .map_err(|error| anyhow::anyhow!("serialize payment PCZT: {error:?}"))?;
    let (funding_pczt, payment_pczt) = if parts.profile_network == NetworkId::Mainnet {
        let coin_type = Network::MainNetwork.network_type().coin_type();
        (
            set_v2_pczt_coin_type(funding_pczt, coin_type)?,
            set_v2_pczt_coin_type(payment_pczt, coin_type)?,
        )
    } else {
        (funding_pczt, payment_pczt)
    };
    ensure!(
        crate::fixture::effect_hash(&funding_pczt)? == parts.original_funding_effect,
        "final funding metadata changed effects"
    );
    ensure!(
        crate::fixture::effect_hash(&payment_pczt)? == parts.original_payment_effect,
        "final payment metadata changed effects"
    );

    Ok(RoundTexFixtureBuild {
        seed: parts.seed,
        funding_pczt,
        payment_pczt,
        expiry_height: u32::from(parts.expiry),
        ephemeral_output_index: u32::try_from(parts.output_index)?,
        ephemeral_index: parts.ephemeral_index,
        ephemeral_pubkey: parts.ephemeral_pubkey,
        tex_address: parts.tex_address,
    })
}

/// Builds a genuine two-round dependency for the exact public synthetic seed.
///
/// The returned negative copies remove only the verified ownership derivation;
/// no trusted classification or accepted prefix is manufactured here.
pub fn build_owned_round_tex_fixture_for_seed_and_network(
    seed: &[u8],
    network: NetworkId,
) -> Result<OwnedLinkedFixtureBuild> {
    let fixture = build_round_tex_fixture_inner(
        network,
        FixtureAccount::CallerSeed(seed),
        RoundTexFixtureEra::Nu6_3,
    )?;
    let funding_effect_hash = crate::fixture::effect_hash(&fixture.funding_pczt)?;
    let payment_effect_hash = crate::fixture::effect_hash(&fixture.payment_pczt)?;
    ensure!(
        funding_effect_hash != payment_effect_hash,
        "linked effects must be distinct"
    );

    let funding = pczt::Pczt::parse(&fixture.funding_pczt)
        .map_err(|error| anyhow::anyhow!("parse owned funding PCZT: {error:?}"))?;
    let payment = pczt::Pczt::parse(&fixture.payment_pczt)
        .map_err(|error| anyhow::anyhow!("parse owned payment PCZT: {error:?}"))?;
    let output_index = usize::try_from(fixture.ephemeral_output_index)?;
    ensure!(
        funding.transparent().outputs().get(output_index).is_some(),
        "owned funding output index"
    );
    ensure!(
        payment.transparent().inputs().len() == 1,
        "owned payment input count"
    );
    ensure!(
        payment.transparent().inputs()[0].prevout_txid() == &funding_effect_hash,
        "owned payment prevout hash"
    );
    ensure!(
        *payment.transparent().inputs()[0].prevout_index() == fixture.ephemeral_output_index,
        "owned payment prevout index"
    );
    let ephemeral_value_zat = *funding.transparent().outputs()[output_index].value();
    ensure!(ephemeral_value_zat > 0, "owned ephemeral value");
    ensure!(
        *payment.transparent().inputs()[0].value() == ephemeral_value_zat,
        "owned payment prevout value"
    );
    ensure!(
        payment.transparent().inputs()[0].script_pubkey()
            == funding.transparent().outputs()[output_index].script_pubkey(),
        "owned payment prevout script"
    );

    let stripped_parent = Redactor::new(funding.clone())
        .redact_transparent_with(|mut bundle| {
            bundle.redact_output(output_index, |mut output| output.clear_bip32_derivation());
        })
        .finish();
    let stripped_child = Redactor::new(payment.clone())
        .redact_transparent_with(|mut bundle| {
            bundle.redact_input(0, |mut input| input.clear_bip32_derivation());
        })
        .finish();
    let stripped_parent_pczt = stripped_parent
        .serialize()
        .map_err(|error| anyhow::anyhow!("serialize stripped funding: {error:?}"))?;
    let stripped_child_pczt = stripped_child
        .serialize()
        .map_err(|error| anyhow::anyhow!("serialize stripped payment: {error:?}"))?;
    ensure!(
        crate::fixture::effect_hash(&stripped_parent_pczt)? == funding_effect_hash,
        "funding ownership annotation changed effects"
    );
    ensure!(
        crate::fixture::effect_hash(&stripped_child_pczt)? == payment_effect_hash,
        "payment ownership annotation changed effects"
    );

    let (account, transparent) = account_contexts_for_seed(network, seed)?;
    let outputs = classify_transparent_outputs(network, &funding, &transparent, 64)?;
    ensure!(
        matches!(
            outputs[output_index].classification,
            TransparentOutputClassification::VerifiedChange {
                scope: vault_core::transparent_inputs::TransparentInputScope::Ephemeral,
                child_index,
                ..
            } if child_index == fixture.ephemeral_index
        ),
        "owned funding output classification"
    );
    let payment_inputs = validate_transparent_inputs(network, &payment, &transparent, 64)?;
    ensure!(payment_inputs.len() == 1, "owned payment validation count");

    let funding_request = SigningRequest::new(
        RequestId::new([0x71; 32]),
        network,
        account.account_commitment(),
        fixture.funding_pczt.clone(),
    )?;
    let funding_validated = validate_spend_v2(
        SpendPolicyV2::provisional(network),
        &funding_request,
        &account,
        SpendScopeV2::Single,
    )?;
    let funding_signature_locations = funding_validated.required_signatures().to_vec();
    let payment_signature_locations = payment_inputs
        .iter()
        .map(|input| SignatureLocationV2 {
            pool: vault_core::spend_v2::ReviewPoolV2::Transparent,
            action_index: input.action_index,
        })
        .collect::<Vec<_>>();
    ensure!(
        payment_signature_locations
            .iter()
            .all(|location| location.pool == vault_core::spend_v2::ReviewPoolV2::Transparent),
        "owned payment signature pool"
    );

    Ok(OwnedLinkedFixtureBuild {
        seed: fixture.seed,
        funding_pczt: fixture.funding_pczt,
        payment_pczt: fixture.payment_pczt,
        stripped_parent_pczt,
        stripped_child_pczt,
        expiry_height: fixture.expiry_height,
        ephemeral_output_index: fixture.ephemeral_output_index,
        payment_input_index: 0,
        ephemeral_value_zat,
        ephemeral_index: fixture.ephemeral_index,
        ephemeral_pubkey: fixture.ephemeral_pubkey,
        funding_effect_hash,
        payment_effect_hash,
        funding_signature_locations,
        payment_signature_locations,
    })
}
