//! Deterministic two-step ZIP 320 fixture built through the pinned wallet APIs.

use std::convert::Infallible;

use anyhow::{Context, Result, ensure};
use nonempty::NonEmpty;
use pczt::roles::updater::Updater;
use secrecy::ExposeSecret;
use transparent::{bundle::OutPoint, keys::TransparentKeyScope};
use zcash_client_backend::{
    data_api::{
        Account, MaxSpendMode, WalletRead,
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
use zcash_primitives::{
    block::BlockHash,
    transaction::{
        TxVersion,
        txid::{TxIdDigester, to_txid},
    },
};
use zcash_protocol::consensus::TEST_NETWORK;
use zcash_protocol::{
    ShieldedPool, consensus::BlockHeight, local_consensus::LocalNetwork, value::Zatoshis,
};

pub const LINKED_TEX_INPUT_VALUE: u64 = 100_000;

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

/// Produces an actual reserved two-step proposal and both original PCZTs.
pub fn build_linked_tex_fixture() -> Result<LinkedTexFixtureBuild> {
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

    let ironwood_fvk = IronwoodFvk(
        state
            .test_account_orchard()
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
    let account = state.get_account();
    let account_id = account.id();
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
    let tpub = account
        .ufvk()
        .and_then(|ufvk| ufvk.transparent())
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
    // The wallet test harness uses a regtest consensus wrapper. The linked
    // profile is fixed to testnet, so update only the recipient's presentation
    // metadata through the public PCZT role API; its script and effects remain
    // the original proposal's exact values.
    let tex_address = Address::Tex([4; 20])
        .to_zcash_address(&TEST_NETWORK)
        .encode();
    let second_pczt = Updater::new(second_pczt)
        .update_transparent_with(|mut bundle| {
            bundle.update_output_with(0, |mut output| {
                output.set_user_address(tex_address.clone());
                Ok(())
            })
        })
        .map_err(|error| anyhow::anyhow!("set testnet TEX metadata: {error:?}"))?
        .finish();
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

    Ok(LinkedTexFixtureBuild {
        seed: state
            .test_seed()
            .context("fixture seed")?
            .expose_secret()
            .clone(),
        funding_pczt: first_pczt
            .serialize()
            .map_err(|error| anyhow::anyhow!("serialize funding PCZT: {error:?}"))?,
        payment_pczt: second_pczt
            .serialize()
            .map_err(|error| anyhow::anyhow!("serialize payment PCZT: {error:?}"))?,
        expiry_height: u32::from(expiry),
        ephemeral_output_index: u32::try_from(output_index)?,
        ephemeral_index: ephemeral_index.index(),
        ephemeral_pubkey,
        tex_address,
    })
}

/// Independently verifies a complete native response against the host's
/// original pair and extracts both transactions. No partial result escapes.
/// The funding proof must belong to the host's original funding PCZT.
pub fn verify_and_finalize_linked_tex(
    proven_funding: &[u8],
    request: &seal_protocol::LinkedTexRequest,
    response: &seal_protocol::LinkedTexResponse,
) -> Result<(
    crate::finalization::FinalizedTransaction,
    crate::finalization::FinalizedTransaction,
)> {
    use crate::finalization::{FinalizedTransaction, verify_and_finalize};
    use pczt::{
        Pczt,
        roles::{
            signer::Signer, spend_finalizer::SpendFinalizer, tx_extractor::TransactionExtractor,
        },
    };

    response.verify_binding(request)?;
    let funding_request = seal_protocol::SigningRequest::new(
        request.funding.request_id,
        request.network,
        request.account_commitment,
        request.funding.pczt().to_vec(),
    )?;
    let funding = verify_and_finalize(
        proven_funding,
        &funding_request,
        request.funding.review_hash,
        &response.funding,
    )?;
    ensure!(
        funding.txid == *request.funding.effect_hash.as_bytes(),
        "funding effect changed"
    );

    let original_payment = Pczt::parse(request.payment.pczt())
        .map_err(|error| anyhow::anyhow!("payment PCZT: {error:?}"))?;
    let payment = Updater::new(original_payment)
        .update_transparent_with(|mut bundle| {
            bundle.update_input_with(0, |mut input| {
                input.set_hash160_preimage(request.funding.ephemeral_pubkey.to_vec());
                Ok(())
            })
        })
        .map_err(|error| anyhow::anyhow!("payment preimage: {error:?}"))?
        .finish();
    let serialized = payment
        .clone()
        .serialize()
        .map_err(|error| anyhow::anyhow!("payment encoding: {error:?}"))?;
    let payment_effect = crate::fixture::effect_hash(&serialized)?;
    ensure!(
        payment_effect == *request.payment.effect_hash.as_bytes(),
        "payment effect changed"
    );
    let mut signer =
        Signer::new(payment).map_err(|error| anyhow::anyhow!("payment signer: {error:?}"))?;
    let signature = secp256k1::ecdsa::Signature::from_der(response.payment.signature.as_bytes())?;
    signer
        .append_transparent_signature(response.payment.input_index as usize, signature)
        .map_err(|error| anyhow::anyhow!("payment signature: {error:?}"))?;
    let payment = SpendFinalizer::new(signer.finish())
        .finalize_spends()
        .map_err(|error| anyhow::anyhow!("payment finalization: {error:?}"))?;
    let payment = TransactionExtractor::new(payment)
        .extract()
        .map_err(|error| anyhow::anyhow!("payment extraction: {error:?}"))?;
    let txid = *payment.txid().as_ref();
    ensure!(
        txid == payment_effect,
        "payment transaction ID differs from reviewed effects"
    );
    let mut bytes = Vec::new();
    payment.write(&mut bytes)?;
    Ok((
        funding,
        FinalizedTransaction {
            bytes,
            txid,
            effect_hash: payment_effect,
        },
    ))
}

#[cfg(test)]
mod tests {
    use pczt::Pczt;

    use super::*;

    #[test]
    fn frozen_native_pair_verifies_both_preserved_signatures_and_current_review() {
        use seal_protocol::Message;
        let request_bytes =
            include_bytes!("../../seal-mobile/test-fixtures/linked-tex-native-vault/request.cbor");
        let response_bytes =
            include_bytes!("../../seal-mobile/test-fixtures/linked-tex-native-vault/response.cbor");
        let Message::LinkedTexRequest(request) = Message::decode(request_bytes).unwrap() else {
            panic!("linked request");
        };
        let response = Message::decode(response_bytes).unwrap();
        assert_eq!(response.encode().unwrap(), response_bytes);
        let Message::LinkedTexResponse(response) = response else {
            panic!("linked response");
        };
        let review: seal_core::linked_tex::LinkedTexReview = serde_json::from_slice(
            include_bytes!("../../seal-mobile/test-fixtures/linked-tex-native-vault/review.json"),
        )
        .unwrap();
        let hash = seal_core::linked_tex::compute_linked_tex_review_hash(&review).unwrap();
        assert_eq!(request.funding.review_hash.as_bytes(), &hash);
        assert_eq!(request.payment.review_hash.as_bytes(), &hash);
        let (funding, payment) = verify_and_finalize_linked_tex(
            include_bytes!(
                "../../seal-mobile/test-fixtures/linked-tex-native-vault/funding-proven.pczt"
            ),
            &request,
            &response,
        )
        .unwrap();
        assert_eq!(funding.txid, *request.funding.effect_hash.as_bytes());
        assert_eq!(payment.txid, *request.payment.effect_hash.as_bytes());
        assert!(!funding.bytes.is_empty() && !payment.bytes.is_empty());
    }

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
