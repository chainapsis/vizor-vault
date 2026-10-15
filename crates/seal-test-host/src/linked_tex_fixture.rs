//! Deterministic two-step ZIP 320 fixture built through the pinned wallet APIs.

use std::{collections::BTreeMap, convert::Infallible};

use anyhow::{Context, Result, ensure};
use nonempty::NonEmpty;
use pczt::roles::updater::Updater;
use secrecy::ExposeSecret;
use serde::{Deserialize, Serialize};
use transparent::{bundle::OutPoint, keys::TransparentKeyScope};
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
use zcash_primitives::{
    block::BlockHash,
    transaction::{
        TxVersion,
        txid::{TxIdDigester, to_txid},
    },
};
use zcash_protocol::{
    ShieldedPool,
    consensus::{BlockHeight, Network, NetworkConstants, Parameters},
    local_consensus::LocalNetwork,
    value::Zatoshis,
};

use seal_protocol::NetworkId;

pub const LINKED_TEX_INPUT_VALUE: u64 = 100_000;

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
pub struct LinkedTexFixtureBuild {
    pub seed: Vec<u8>,
    pub funding_pczt: Vec<u8>,
    pub payment_pczt: Vec<u8>,
    pub expiry_height: u32,
    pub ephemeral_output_index: u32,
    pub ephemeral_index: u32,
    pub ephemeral_pubkey: [u8; 33],
    pub tex_address: String,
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
pub fn build_linked_tex_fixture() -> Result<LinkedTexFixtureBuild> {
    build_linked_tex_fixture_for_network(NetworkId::Testnet)
}

/// Produces an actual reserved two-step proposal and original PCZTs for `profile_network`.
pub fn build_linked_tex_fixture_for_network(
    profile_network: NetworkId,
) -> Result<LinkedTexFixtureBuild> {
    let activation = BlockHeight::from_u32(100_000);
    let network = LocalNetwork {
        nu6: Some(activation),
        nu6_1: Some(activation),
        nu6_2: Some(activation),
        nu6_3: Some(activation),
        ..TestBuilder::<(), ()>::DEFAULT_NETWORK
    };
    let mut state = TestDsl::from(
        TestBuilder::new()
            .with_network(network)
            .with_data_store_factory(TestDbFactory::default())
            .with_block_cache(BlockCache::new())
            .with_account_from_sapling_activation(BlockHash([0; 32])),
    )
    .build::<OrchardPoolTester>();

    let seed = state
        .test_seed()
        .context("fixture seed")?
        .expose_secret()
        .clone();
    let (account_id, account_ufvk) = match profile_network {
        NetworkId::Testnet => {
            let account = state.get_account();
            (
                account.id(),
                account.ufvk().context("fixture account UFVK")?.clone(),
            )
        }
        NetworkId::Mainnet => {
            let usk =
                UnifiedSpendingKey::from_seed(&Network::MainNetwork, &seed, zip32::AccountId::ZERO)
                    .map_err(|error| {
                        anyhow::anyhow!("derive mainnet fixture account: {error:?}")
                    })?;
            let ufvk = usk.to_unified_full_viewing_key();
            let birthday =
                AccountBirthday::from_sapling_activation(state.network(), BlockHash([0; 32]));
            let account = state
                .wallet_mut()
                .import_account_ufvk(
                    "mainnet linked TEX fixture",
                    &ufvk,
                    &birthday,
                    AccountPurpose::Spending { derivation: None },
                    None,
                )
                .map_err(|error| anyhow::anyhow!("import mainnet fixture account: {error:?}"))?;
            (account.id(), ufvk)
        }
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

    let expiry = BlockHeight::from(proposal.min_target_height()) + 40;
    let first_step = proposal.steps().first().clone();
    let first_proposal = singleton_proposal(&proposal, first_step.clone())?;
    let first_pczt = state
        .create_pczt_from_proposal::<Infallible, _, Infallible>(
            account_id,
            OvkPolicy::Sender,
            &first_proposal,
            Some(expiry),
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
    let (output_index, txout, _address, metadata) = matched.context("ephemeral output")?;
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
    let second_pczt = state
        .create_pczt_from_proposal::<Infallible, _, Infallible>(
            account_id,
            OvkPolicy::Sender,
            &second_proposal,
            Some(expiry),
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
    if profile_network == NetworkId::Mainnet {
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
    let funding_pczt = first_pczt
        .serialize()
        .map_err(|error| anyhow::anyhow!("serialize funding PCZT: {error:?}"))?;
    let payment_pczt = second_pczt
        .serialize()
        .map_err(|error| anyhow::anyhow!("serialize payment PCZT: {error:?}"))?;
    let (funding_pczt, payment_pczt) = if profile_network == NetworkId::Mainnet {
        let coin_type = presentation_network.network_type().coin_type();
        (
            set_v2_pczt_coin_type(funding_pczt, coin_type)?,
            set_v2_pczt_coin_type(payment_pczt, coin_type)?,
        )
    } else {
        (funding_pczt, payment_pczt)
    };

    Ok(LinkedTexFixtureBuild {
        seed,
        funding_pczt,
        payment_pczt,
        expiry_height: u32::from(expiry),
        ephemeral_output_index: u32::try_from(output_index)?,
        ephemeral_index: ephemeral_index.index(),
        ephemeral_pubkey,
        tex_address,
    })
}

#[cfg(test)]
mod tests {
    use pczt::Pczt;

    use super::*;

    #[test]
    fn wallet_proposal_builds_exact_linked_original_pczts() {
        let fixture = build_linked_tex_fixture().unwrap();
        assert!(fixture.tex_address.starts_with("tex"));
        assert!(!fixture.seed.is_empty());

        let funding = Pczt::parse(&fixture.funding_pczt).unwrap();
        let payment = Pczt::parse(&fixture.payment_pczt).unwrap();
        assert_eq!(*funding.global().tx_version(), 6);
        assert_eq!(*payment.global().tx_version(), 6);
        assert_eq!(*funding.global().expiry_height(), fixture.expiry_height);
        assert_eq!(*payment.global().expiry_height(), fixture.expiry_height);
        assert_eq!(funding.ironwood().actions().len(), 2);
        assert_eq!(payment.transparent().inputs().len(), 1);
        assert_eq!(payment.transparent().outputs().len(), 1);
    }
}
