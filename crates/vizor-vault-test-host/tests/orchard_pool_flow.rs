//! Public producer regressions for the post-NU6.3 Orchard turnstile.

use std::convert::Infallible;

use incrementalmerkletree::Retention;
use orchard::keys::{FullViewingKey, Scope, SpendingKey};
use pczt::{
    Pczt,
    roles::{creator::Creator, io_finalizer::IoFinalizer, updater::Updater},
};
use rand::{SeedableRng, rngs::StdRng};
use shardtree::{ShardTree, store::memory::MemoryShardStore};
use transparent::{
    bundle::{OutPoint, TxOut},
    keys::{NonHardenedChildIndex, TransparentKeyScope},
};
use vizor_vault_core::{
    SupportedConsensusBranch, signing_round_verification::SigningRoundLimits,
    signing_round_verification::SigningRoundPrepareError, spend::SpendError, spend::SpendPolicy,
    spend::SpendScope,
};
use vizor_vault_protocol::{
    NetworkId, RequestId, SigningRequest,
    logical_manifest::LogicalOperationId,
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};
use vizor_vault_store::native_vault::VaultDraft;
use vizor_vault_test_host::fixture::{
    SYNTHETIC_VAULT_SEED, signer_view_bytes, synthetic_target_height,
};
use zcash_keys::{
    address::{Address, UnifiedAddress},
    keys::UnifiedSpendingKey,
};
use zcash_primitives::transaction::{
    TxVersion,
    builder::{BuildConfig, Builder, BundlePadding},
    fees::fixed::FeeRule,
};
use zcash_protocol::{
    consensus::{NetworkConstants, Parameters},
    memo::MemoBytes,
    value::Zatoshis,
};

const NU8_MAINNET_ACTIVATION_HEIGHT: u32 = 3_685_000;
const INPUT: u64 = 1_000_000;
const FEE: u64 = 30_000;

#[derive(Clone, Copy, Debug)]
enum Funding {
    Transparent,
    Ironwood,
    Orchard,
    Mixed,
    SaplingOrchard,
}

#[derive(Clone, Copy, Debug)]
enum Destination {
    Orchard,
    OrchardNeutral,
    ExternalOrchard,
    Ironwood,
    ExternalIronwood,
    Receive(orchard::Address),
    Transparent,
}

fn public_note(
    fvk: &FullViewingKey,
    tag: u8,
    orchard_pool: bool,
) -> (orchard::Note, orchard::tree::MerklePath) {
    // Standalone public notes with genuine commitments/witnesses, not chain
    // funding. Orchard and Ironwood retain their distinct note versions.
    let version = if orchard_pool {
        orchard::bundle::BundleVersion::orchard_v3()
    } else {
        orchard::bundle::BundleVersion::ironwood_v3()
    };
    let mut builder = orchard::builder::Builder::new(
        orchard::builder::BundleType::DEFAULT,
        version,
        version.default_flags(),
        orchard::Anchor::empty_tree(),
    )
    .unwrap();
    if orchard_pool {
        builder
            .add_change_output(
                fvk.clone(),
                None,
                fvk.address_at(u32::from(tag), Scope::External),
                orchard::value::NoteValue::from_raw(INPUT),
                MemoBytes::empty().into_bytes(),
            )
            .unwrap();
    } else {
        builder
            .add_output(
                None,
                fvk.address_at(u32::from(tag), Scope::External),
                orchard::value::NoteValue::from_raw(INPUT),
                MemoBytes::empty().into_bytes(),
            )
            .unwrap();
    }
    let (bundle, metadata) = builder
        .build::<i64>(&mut StdRng::from_seed([tag; 32]))
        .unwrap()
        .unwrap();
    let action = &bundle.actions()[metadata.output_action_index(0).unwrap()];
    let incoming = fvk.to_ivk(Scope::External).prepare();
    let (note, _, _) = if orchard_pool {
        zcash_note_encryption::try_note_decryption(
            &orchard::note_encryption::OrchardDomain::for_action(action),
            &incoming,
            action,
        )
    } else {
        zcash_note_encryption::try_note_decryption(
            &orchard::note_encryption::IronwoodDomain::for_action(action),
            &incoming,
            action,
        )
    }
    .unwrap();
    let cmx: orchard::note::ExtractedNoteCommitment = note.commitment().into();
    let leaf = orchard::tree::MerkleHashOrchard::from_cmx(&cmx);
    let mut tree = ShardTree::<_, 32, 16>::new(MemoryShardStore::<_, u32>::empty(), 100);
    tree.append(leaf, Retention::Marked).unwrap();
    tree.checkpoint(1).unwrap();
    let path = tree
        .witness_at_checkpoint_depth(0.into(), 0)
        .unwrap()
        .unwrap();
    (note, path.into())
}

fn produce(
    network: NetworkId,
    branch: SupportedConsensusBranch,
    funding: Funding,
    destination: Destination,
) -> Pczt {
    produce_version(network, branch, funding, destination, None)
}

fn produce_version(
    network: NetworkId,
    branch: SupportedConsensusBranch,
    funding: Funding,
    destination: Destination,
    version: Option<TxVersion>,
) -> Pczt {
    produce_with_expiry(network, branch, funding, destination, version, None)
}

/// `expiry` replaces the Builder's expiry before IO finalization, so the dummy
/// signatures and sighash commit to it and expiry is the only changed fact.
fn produce_with_expiry(
    network: NetworkId,
    branch: SupportedConsensusBranch,
    funding: Funding,
    destination: Destination,
    version: Option<TxVersion>,
    expiry: Option<u32>,
) -> Pczt {
    let params = vizor_vault_test_host::fixture::synthetic_schedule(network);
    let target = synthetic_target_height(network, branch).unwrap();
    produce_at_height(params, target, funding, destination, version, expiry)
}

fn produce_at_height(
    params: impl Parameters + Copy,
    target: u32,
    funding: Funding,
    destination: Destination,
    version: Option<TxVersion>,
    expiry: Option<u32>,
) -> Pczt {
    let coin = params.network_type().coin_type();
    let fvk = FullViewingKey::from(
        &SpendingKey::from_zip32_seed(&SYNTHETIC_VAULT_SEED, coin, zip32::AccountId::ZERO).unwrap(),
    );
    let orchard = matches!(
        funding,
        Funding::Orchard | Funding::Mixed | Funding::SaplingOrchard
    )
    .then(|| public_note(&fvk, 0x71, true));
    let ironwood = matches!(funding, Funding::Ironwood | Funding::Mixed)
        .then(|| public_note(&fvk, 0x72, false));
    let has_orchard = orchard.is_some()
        || matches!(
            destination,
            Destination::Orchard | Destination::OrchardNeutral | Destination::ExternalOrchard
        );
    let has_ironwood = ironwood.is_some()
        || matches!(
            destination,
            Destination::Ironwood
                | Destination::ExternalIronwood
                | Destination::Receive(_)
                | Destination::ExternalOrchard
        );
    let sapling = matches!(funding, Funding::SaplingOrchard).then(|| {
        let key = zcash_keys::keys::sapling::spending_key(
            &SYNTHETIC_VAULT_SEED,
            coin,
            zip32::AccountId::ZERO,
        )
        .to_diversifiable_full_viewing_key();
        let note = sapling::Note::from_parts(
            key.default_address().1,
            sapling::value::NoteValue::from_raw(INPUT),
            sapling::Rseed::AfterZip212([0x7b; 32]),
        );
        let leaf = sapling::Node::from_cmu(&note.cmu());
        let mut tree =
            ShardTree::<_, 32, 16>::new(MemoryShardStore::<sapling::Node, u32>::empty(), 100);
        tree.append(leaf, Retention::Marked).unwrap();
        tree.checkpoint(target - 1).unwrap();
        let path = tree
            .witness_at_checkpoint_depth(0.into(), 0)
            .unwrap()
            .unwrap();
        (key, note, path)
    });
    let mut builder = Builder::new(
        params,
        target.into(),
        BuildConfig::Standard {
            sapling_anchor: sapling
                .as_ref()
                .map(|(_, note, path)| path.root(sapling::Node::from_cmu(&note.cmu())).into()),
            orchard_anchor: has_orchard.then(|| {
                orchard
                    .as_ref()
                    .map_or_else(orchard::Anchor::empty_tree, |(note, path)| {
                        path.root(note.commitment().into())
                    })
            }),
            ironwood_anchor: has_ironwood.then(|| {
                ironwood
                    .as_ref()
                    .map_or_else(orchard::Anchor::empty_tree, |(note, path)| {
                        path.root(note.commitment().into())
                    })
            }),
            orchard_padding: BundlePadding::DEFAULT,
            ironwood_padding: BundlePadding::DEFAULT,
        },
    );
    if let Some((note, path)) = orchard {
        builder
            .add_orchard_spend::<Infallible>(fvk.clone(), note, path)
            .unwrap();
    }
    if let Some((note, path)) = ironwood {
        builder
            .add_ironwood_spend::<Infallible>(fvk.clone(), note, path)
            .unwrap();
    }
    if let Some((key, note, path)) = sapling {
        builder
            .add_sapling_spend::<Infallible>(key.fvk().clone(), note, path)
            .unwrap();
        for address in [key.default_address().1, key.change_address().1] {
            builder
                .add_sapling_output::<Infallible>(None, address, Zatoshis::ZERO, MemoBytes::empty())
                .unwrap();
        }
    }
    let full =
        UnifiedSpendingKey::from_seed(&params, &SYNTHETIC_VAULT_SEED, zip32::AccountId::ZERO)
            .unwrap()
            .to_unified_full_viewing_key();
    let public = full
        .p2pkh()
        .unwrap()
        .derive_address_pubkey(TransparentKeyScope::EXTERNAL, NonHardenedChildIndex::ZERO)
        .unwrap();
    if matches!(funding, Funding::Transparent) {
        let address = transparent::address::TransparentAddress::from_pubkey(&public);
        builder
            .add_transparent_p2pkh_input(
                public,
                OutPoint::new([0x73; 32], 0),
                TxOut::new(Zatoshis::const_from_u64(INPUT), address.script().into()),
            )
            .unwrap();
    }
    let remaining = INPUT
        * if matches!(funding, Funding::Mixed | Funding::SaplingOrchard) {
            2
        } else {
            1
        }
        - FEE;
    let external_fvk = FullViewingKey::from(
        &SpendingKey::from_zip32_seed(&[0x74; 64], coin, zip32::AccountId::ZERO).unwrap(),
    );
    let external = external_fvk.address_at(0u32, Scope::External);
    let t_address = transparent::address::TransparentAddress::PublicKeyHash([0x75; 20]);
    match destination {
        Destination::Orchard | Destination::OrchardNeutral | Destination::ExternalOrchard => {
            for i in 0..2u32 {
                builder
                    .add_orchard_change_output::<Infallible>(
                        if i == 0 && matches!(destination, Destination::ExternalOrchard) {
                            external_fvk.clone()
                        } else {
                            fvk.clone()
                        },
                        None,
                        if i == 0 && matches!(destination, Destination::ExternalOrchard) {
                            external
                        } else {
                            fvk.address_at(i, Scope::Internal)
                        },
                        Zatoshis::from_u64(if i == 0 {
                            if matches!(destination, Destination::ExternalOrchard) {
                                INPUT / 2
                            } else if matches!(destination, Destination::OrchardNeutral) {
                                INPUT
                            } else {
                                remaining
                            }
                        } else {
                            0
                        })
                        .unwrap(),
                        MemoBytes::empty(),
                    )
                    .unwrap();
            }
        }
        Destination::Ironwood | Destination::ExternalIronwood | Destination::Receive(_) => {
            for i in 0..2u32 {
                builder
                    .add_ironwood_output::<Infallible>(
                        None,
                        match (i, destination) {
                            (0, Destination::ExternalIronwood) => external,
                            (0, Destination::Receive(address)) => address,
                            _ => fvk.address_at(i, Scope::Internal),
                        },
                        Zatoshis::from_u64(if i == 0 { remaining } else { 0 }).unwrap(),
                        MemoBytes::empty(),
                    )
                    .unwrap();
            }
        }
        Destination::Transparent => {
            builder
                .add_transparent_output(&t_address, Zatoshis::from_u64(remaining).unwrap())
                .unwrap();
        }
    }
    if matches!(
        destination,
        Destination::OrchardNeutral | Destination::ExternalOrchard
    ) {
        builder
            .add_ironwood_output::<Infallible>(
                None,
                fvk.address_at(2u32, Scope::Internal),
                Zatoshis::from_u64(
                    remaining
                        - if matches!(destination, Destination::ExternalOrchard) {
                            INPUT / 2
                        } else {
                            INPUT
                        },
                )
                .unwrap(),
                MemoBytes::empty(),
            )
            .unwrap();
    }
    if let Some(version) = version {
        builder.propose_version::<Infallible>(version).unwrap();
    }
    let mut built = builder
        .build_for_pczt(
            StdRng::from_seed([0x76; 32]),
            &FeeRule::non_standard(Zatoshis::const_from_u64(FEE)),
        )
        .unwrap();
    if let Some(version) = version {
        assert_eq!(built.pczt_parts.version, version);
    }
    if let Some(expiry) = expiry {
        built.pczt_parts.expiry_height = expiry.into();
    }
    let created = Creator::build_from_parts(built.pczt_parts).unwrap();
    let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(&SYNTHETIC_VAULT_SEED)
        .unwrap()
        .to_bytes();
    let path = vec![44 | 0x8000_0000, coin | 0x8000_0000, 0x8000_0000, 0, 0];
    let external_address = UnifiedAddress::from_receivers(Some(external), None, None, None, None)
        .unwrap()
        .encode(&params);
    let external_indices: Vec<_> = created
        .ironwood()
        .actions()
        .iter()
        .enumerate()
        .filter_map(|(i, a)| {
            (a.output().recipient() == &Some(external.to_raw_address_bytes())).then_some(i)
        })
        .collect();
    let updated = Updater::new(created)
        .update_transparent_with(|mut bundle| {
            if matches!(funding, Funding::Transparent) {
                bundle.update_input_with(0, |mut input| {
                    input.set_bip32_derivation(
                        public.serialize(),
                        transparent::pczt::Bip32Derivation::parse(fingerprint, path).unwrap(),
                    );
                    Ok(())
                })?;
            }
            if matches!(destination, Destination::Transparent) {
                bundle.update_output_with(0, |mut output| {
                    output.set_user_address(Address::Transparent(t_address).encode(&params));
                    Ok(())
                })?;
            }
            Ok(())
        })
        .unwrap()
        .update_ironwood_with(|mut bundle| {
            for i in external_indices {
                bundle.update_action_with(i, |mut action| {
                    action.set_output_user_address(external_address.clone());
                    Ok(())
                })?;
            }
            Ok(())
        })
        .unwrap()
        .finish();
    IoFinalizer::new(updated).finalize_io().unwrap()
}

fn round(
    network: NetworkId,
    commitment: vizor_vault_protocol::AccountCommitment,
    original: &Pczt,
) -> SigningRoundRequest {
    let child = SigningRequest::new(
        RequestId::new([0x77; 32]),
        network,
        commitment,
        signer_view_bytes(&original.clone().serialize().unwrap()).unwrap(),
    )
    .unwrap();

    SigningRoundRequest::new(
        LogicalOperationId::new([0x78; 32]),
        network,
        commitment,
        vec![SigningRoundRequestChild::new(0, child)],
    )
    .unwrap()
}

#[test]
fn transparent_and_pq_coins_shield_to_the_displayed_receive_address() {
    use vizor_vault_core::spend::OutputRole;
    use vizor_vault_test_host::pq_wallet::{PqWallet, Receiver};
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let mut words = [0; 24];
        words[23] = 102;
        let identity = VaultDraft::restore_for_network(&words, network)
            .unwrap()
            .complete_restore()
            .unwrap()
            .process_viewing_identity()
            .unwrap();
        let signing = identity.signing_account();
        let account = signing.account_context();
        let shown = account.shielded_receive_address([0x37; 11]).unwrap();
        let params = vizor_vault_core::consensus_parameters::network_parameters(network);
        let Address::Unified(ua) = Address::decode(&params, &shown).unwrap() else {
            panic!("expected a unified receive address");
        };
        let receiver = *ua.orchard().unwrap();
        let branch = SupportedConsensusBranch::Nu8;
        let transparent = produce_version(
            network,
            branch,
            Funding::Transparent,
            Destination::Receive(receiver),
            Some(TxVersion::V6),
        );
        let request = round(network, account.account_commitment(), &transparent);
        let wallet = PqWallet::public_on(network, "").unwrap();
        let mut shield = wallet.shield().unwrap();
        shield.outputs[0].to = Receiver::IronwoodAddress(receiver.to_raw_address_bytes());
        let pq = SigningRequest::new(
            RequestId::new([1; 32]),
            network,
            account.account_commitment(),
            wallet.build(&shield).unwrap().pczt,
        )
        .unwrap();
        for child in [request.children()[0].request(), &pq] {
            let member = signing
                .validate_member(
                    SpendPolicy::provisional_exact(network, branch),
                    child,
                    SpendScope::Single,
                )
                .unwrap();
            let outputs: Vec<_> = member
                .review()
                .outputs
                .iter()
                .filter(|o| o.amount_zat != 0)
                .collect();
            assert_eq!(outputs.len(), 1);
            assert_eq!(outputs[0].address, shown);
            assert_eq!(outputs[0].role, OutputRole::OwnedExternalPayment);
            assert!(!outputs[0].role.leaves_account());
        }
    }
}

fn check_inflow(funding: Funding) {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        for branch in [
            SupportedConsensusBranch::Nu6_3,
            SupportedConsensusBranch::Nu7,
            SupportedConsensusBranch::Nu8,
        ] {
            let original = produce(network, branch, funding, Destination::Orchard);
            assert!(original.sapling().spends().is_empty());
            assert!(
                original.orchard().value_sum().1,
                "genuine negative Orchard balance"
            );
            let mut words = [0; 24];
            words[23] = 102;
            let material = VaultDraft::restore_for_network(&words, network)
                .unwrap()
                .complete_restore()
                .unwrap();
            let identity = material.process_viewing_identity().unwrap();
            let export = material.account_export().unwrap();
            let request = round(network, export.account_commitment, &original);
            if !matches!(funding, Funding::Transparent) {
                let core =
                    vizor_vault_core::signing_account::SigningAccountContext::from_account_export(
                        &export,
                    )
                    .unwrap()
                    .validate_member(
                        SpendPolicy::provisional_exact(network, branch),
                        request.children()[0].request(),
                        SpendScope::Single,
                    );
                assert!(
                    matches!(core, Err(SpendError::OrchardInflow)),
                    "exact shared pool cause"
                );
            }
            let result = identity.prepare_signing_request(
                SpendPolicy::provisional_exact(network, branch),
                request,
                SigningRoundLimits::for_signing_request().unwrap(),
            );
            assert!(
                matches!(result, Err(SigningRoundPrepareError::OrchardInflow)),
                "{funding:?}/{network:?}/{branch:?}: net inflow must be refused before approval; error={:?}",
                result.err()
            );
        }
    }
}

#[test]
fn transparent_funding_cannot_increase_orchard_before_approval() {
    check_inflow(Funding::Transparent);
}

#[test]
fn ironwood_funding_cannot_increase_orchard_before_approval() {
    check_inflow(Funding::Ironwood);
}

#[test]
fn mixed_funding_cannot_increase_orchard_before_approval() {
    check_inflow(Funding::Mixed);
}

#[test]
fn orchard_change_and_outflow_still_prepare() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        for branch in [
            SupportedConsensusBranch::Nu6_3,
            SupportedConsensusBranch::Nu7,
            SupportedConsensusBranch::Nu8,
        ] {
            for destination in [
                Destination::Orchard,
                Destination::Ironwood,
                Destination::ExternalIronwood,
                Destination::Transparent,
            ] {
                let original = produce(network, branch, Funding::Orchard, destination);
                assert!(!original.orchard().value_sum().1);
                let mut words = [0; 24];
                words[23] = 102;
                let material = VaultDraft::restore_for_network(&words, network)
                    .unwrap()
                    .complete_restore()
                    .unwrap();
                let request = round(
                    network,
                    material.account_export().unwrap().account_commitment,
                    &original,
                );
                let identity = material.process_viewing_identity().unwrap();
                let result = identity.prepare_signing_request(
                    SpendPolicy::provisional_exact(network, branch),
                    request,
                    SigningRoundLimits::for_signing_request().unwrap(),
                );
                assert!(
                    result.is_ok(),
                    "{network:?}/{branch:?}/{destination:?}: {:?}",
                    result.err()
                );
            }
        }
    }
}

#[test]
fn zero_orchard_balance_is_admitted_when_ironwood_pays_the_fee() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        for branch in [
            SupportedConsensusBranch::Nu6_3,
            SupportedConsensusBranch::Nu7,
            SupportedConsensusBranch::Nu8,
        ] {
            let original = produce(network, branch, Funding::Mixed, Destination::OrchardNeutral);
            assert_eq!(original.orchard().value_sum().0, 0);
            let mut words = [0; 24];
            words[23] = 102;
            let material = VaultDraft::restore_for_network(&words, network)
                .unwrap()
                .complete_restore()
                .unwrap();
            let request = round(
                network,
                material.account_export().unwrap().account_commitment,
                &original,
            );
            let identity = material.process_viewing_identity().unwrap();
            assert!(
                identity
                    .prepare_signing_request(
                        SpendPolicy::provisional_exact(network, branch),
                        request,
                        SigningRoundLimits::for_signing_request().unwrap()
                    )
                    .is_ok()
            );
        }
    }
}

#[test]
fn v5_orchard_inflow_is_refused_and_outflow_is_preserved() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        for branch in [
            SupportedConsensusBranch::Nu6_3,
            SupportedConsensusBranch::Nu7,
            SupportedConsensusBranch::Nu8,
        ] {
            let mut words = [0; 24];
            words[23] = 102;
            let material = VaultDraft::restore_for_network(&words, network)
                .unwrap()
                .complete_restore()
                .unwrap();
            let export = material.account_export().unwrap();
            let identity = material.process_viewing_identity().unwrap();
            for (funding, destination, admitted) in [
                (Funding::Transparent, Destination::Orchard, false),
                (Funding::Orchard, Destination::Transparent, true),
            ] {
                let original =
                    produce_version(network, branch, funding, destination, Some(TxVersion::V5));
                assert_eq!(*original.global().tx_version(), 5);
                let request = round(network, export.account_commitment, &original);
                let result = identity.prepare_signing_request(
                    SpendPolicy::provisional_exact(network, branch),
                    request,
                    SigningRoundLimits::for_signing_request().unwrap(),
                );
                if admitted {
                    assert!(result.is_ok(), "V5 outflow: {:?}", result.err());
                } else {
                    assert!(
                        matches!(result, Err(SigningRoundPrepareError::OrchardInflow)),
                        "V5 inflow: {:?}",
                        result.err()
                    );
                }
            }
        }
    }
}

#[test]
fn sapling_cannot_fund_an_external_orchard_destination_even_with_orchard_outflow() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        for branch in [
            SupportedConsensusBranch::Nu6_3,
            SupportedConsensusBranch::Nu7,
            SupportedConsensusBranch::Nu8,
        ] {
            let original = produce(
                network,
                branch,
                Funding::SaplingOrchard,
                Destination::ExternalOrchard,
            );
            assert!(!original.orchard().value_sum().1);
            assert!(original.orchard().value_sum().0 > 0);
            let mut words = [0; 24];
            words[23] = 102;
            let material = VaultDraft::restore_for_network(&words, network)
                .unwrap()
                .complete_restore()
                .unwrap();
            let export = material.account_export().unwrap();
            let request = round(network, export.account_commitment, &original);
            let core =
                vizor_vault_core::signing_account::SigningAccountContext::from_account_export(
                    &export,
                )
                .unwrap()
                .validate_member(
                    SpendPolicy::provisional_exact(network, branch),
                    request.children()[0].request(),
                    SpendScope::Single,
                );
            assert!(matches!(core, Err(SpendError::InvalidCommitment(_))));
            let identity = material.process_viewing_identity().unwrap();
            let native = identity.prepare_signing_request(
                SpendPolicy::provisional_exact(network, branch),
                request,
                SigningRoundLimits::for_signing_request().unwrap(),
            );
            assert!(matches!(
                native,
                Err(SigningRoundPrepareError::InvalidTransaction(
                    SpendError::InvalidCommitment(_)
                ))
            ));
        }
    }
}

#[test]
fn nu7_and_nu8_full_signing_proves_extracts_and_exports() {
    let mut lines = Vec::new();
    let mut mismatches = Vec::new();
    let mut nu8_ok = 0;
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        for (name, funding, destination, version) in [
            (
                "transparent-to-ironwood-v6",
                Funding::Transparent,
                Destination::Ironwood,
                Some(TxVersion::V6),
            ),
            (
                "transparent-to-transparent-v5",
                Funding::Transparent,
                Destination::Transparent,
                Some(TxVersion::V5),
            ),
            (
                "transparent-to-transparent-v6",
                Funding::Transparent,
                Destination::Transparent,
                Some(TxVersion::V6),
            ),
            (
                "orchard-to-transparent-v5",
                Funding::Orchard,
                Destination::Transparent,
                Some(TxVersion::V5),
            ),
            (
                "orchard-to-transparent-v6",
                Funding::Orchard,
                Destination::Transparent,
                Some(TxVersion::V6),
            ),
            (
                "orchard-to-external-ironwood-v6",
                Funding::Orchard,
                Destination::ExternalIronwood,
                Some(TxVersion::V6),
            ),
            (
                "orchard-to-orchard-v6",
                Funding::Orchard,
                Destination::Orchard,
                Some(TxVersion::V6),
            ),
            (
                "mixed-orchard-ironwood-v6",
                Funding::Mixed,
                Destination::OrchardNeutral,
                Some(TxVersion::V6),
            ),
        ] {
            let mut outcomes = Vec::new();
            for branch in [SupportedConsensusBranch::Nu7, SupportedConsensusBranch::Nu8] {
                let original = produce_version(network, branch, funding, destination, version);
                assert_eq!(*original.global().consensus_branch_id(), u32::from(branch));
                let label = format!("{branch:?}/{network:?}/{name}");
                assert_eq!(
                    *original.global().tx_version(),
                    if version == Some(TxVersion::V5) { 5 } else { 6 },
                    "{label}"
                );
                let prefix = if branch == SupportedConsensusBranch::Nu8 {
                    "nu8"
                } else {
                    "nu7"
                };
                match vizor_vault_test_host::nu8_export::sign_prove_extract(
                    network, &original, None,
                ) {
                    Ok(signed) => {
                        let tx_version = *original.global().tx_version();
                        lines.push(format!(
                            "{label}: ok v{tx_version} pools={:?}",
                            signed.signature_pools
                        ));
                        vizor_vault_test_host::nu8_export::export_case(
                            &format!("{prefix}-{name}-{network:?}"),
                            network,
                            &original,
                            &signed,
                        )
                        .unwrap();
                        if branch == SupportedConsensusBranch::Nu8 {
                            nu8_ok += 1;
                        }
                        outcomes.push(Ok(()));
                    }
                    Err(error) => {
                        lines.push(format!("{label}: refused {error:#}"));
                        outcomes.push(Err(format!("{error:#}")
                            .replace("Nu8", "NuX")
                            .replace("Nu7", "NuX")));
                    }
                }
            }
            if outcomes[0] != outcomes[1] {
                mismatches.push(format!(
                    "{network:?}/{name}: NU7={:?} NU8={:?}",
                    outcomes[0], outcomes[1]
                ));
            }
        }
    }
    for line in &lines {
        eprintln!("NU8-SIGN {line}");
    }
    assert!(mismatches.is_empty(), "{mismatches:#?}");
    assert!(nu8_ok > 0);
}

// Use the configured network schedule here, independently of the synthetic
// NU7/NU8 comparison above. A matched pair of refusals is not a signing pass.
fn sign_mainnet_nu8_v6(funding: Funding, destination: Destination, expiry: Option<u32>) {
    use vizor_vault_core::consensus_parameters::network_parameters;
    use vizor_vault_protocol::PoolId;
    use zcash_primitives::transaction::{Transaction, builder::NU8_DEFAULT_TX_EXPIRY_DELTA};
    use zcash_protocol::consensus::BranchId;

    let network = NetworkId::Mainnet;
    let floor = NU8_MAINNET_ACTIVATION_HEIGHT;
    let original = produce_at_height(
        network_parameters(network),
        floor,
        funding,
        destination,
        Some(TxVersion::V6),
        expiry,
    );
    let expected_expiry = expiry.unwrap_or(floor + NU8_DEFAULT_TX_EXPIRY_DELTA);
    assert_eq!(
        *original.global().consensus_branch_id(),
        u32::from(BranchId::Nu8)
    );
    assert_eq!(*original.global().tx_version(), 6);
    assert_eq!(*original.global().expiry_height(), expected_expiry);

    let signed =
        vizor_vault_test_host::nu8_export::sign_prove_extract(network, &original, None).unwrap();
    let expected: &[PoolId] = match (funding, destination) {
        (Funding::Transparent, Destination::Transparent) => &[PoolId::Transparent],
        (Funding::Orchard, Destination::Transparent) => &[PoolId::Orchard],
        // The two internal change outputs each require a wallet-controlled
        // zero-valued spend in addition to the funded spend.
        (Funding::Orchard, Destination::Orchard) => &[PoolId::Orchard; 3],
        _ => unreachable!("unexpected Mainnet fixture"),
    };
    assert_eq!(signed.signature_pools, expected);
    let tx = Transaction::read(&signed.tx_bytes[..], BranchId::Nu8).unwrap();
    assert_eq!(tx.consensus_branch_id(), BranchId::Nu8);
    assert_eq!(tx.version(), TxVersion::V6);
    assert_eq!(u32::from(tx.expiry_height()), expected_expiry);
}

#[test]
fn mainnet_nu8_v6_transparent_to_transparent_signs_and_extracts_at_activation() {
    let floor = NU8_MAINNET_ACTIVATION_HEIGHT;
    for expiry in [Some(floor), Some(floor + 1), None] {
        sign_mainnet_nu8_v6(Funding::Transparent, Destination::Transparent, expiry);
    }
}

#[test]
fn mainnet_nu8_v6_orchard_to_transparent_signs_and_extracts_at_activation() {
    sign_mainnet_nu8_v6(Funding::Orchard, Destination::Transparent, None);
}

#[test]
fn mainnet_nu8_v6_orchard_to_orchard_signs_and_extracts_at_activation() {
    sign_mainnet_nu8_v6(Funding::Orchard, Destination::Orchard, None);
}

#[test]
fn ordinary_nu8_pczt_expiry_tracks_activation_while_nu7_can_cross_it() {
    use zcash_protocol::consensus::{Network, NetworkUpgrade};

    for (network, activation) in [
        (NetworkId::Mainnet, NU8_MAINNET_ACTIVATION_HEIGHT),
        (
            NetworkId::Testnet,
            u32::from(
                Network::TestNetwork
                    .activation_height(NetworkUpgrade::Nu8)
                    .unwrap(),
            ),
        ),
    ] {
        let mut words = [0; 24];
        words[23] = 102;
        let material = VaultDraft::restore_for_network(&words, network)
            .unwrap()
            .complete_restore()
            .unwrap();
        let account =
            vizor_vault_core::signing_account::SigningAccountContext::from_account_export(
                &material.account_export().unwrap(),
            )
            .unwrap();
        for branch in [SupportedConsensusBranch::Nu7, SupportedConsensusBranch::Nu8] {
            for expiry in [activation - 1, activation, activation + 1] {
                let pczt = produce_with_expiry(
                    network,
                    branch,
                    Funding::Transparent,
                    Destination::Transparent,
                    Some(TxVersion::V6),
                    Some(expiry),
                );
                assert_eq!(*pczt.global().consensus_branch_id(), u32::from(branch));
                assert_eq!(*pczt.global().expiry_height(), expiry);
                let request = SigningRequest::new(
                    RequestId::new([0x83; 32]),
                    network,
                    account.account_export().account_commitment,
                    signer_view_bytes(&pczt.serialize().unwrap()).unwrap(),
                )
                .unwrap();
                let result = account.validate_member(
                    SpendPolicy::provisional_exact(network, branch),
                    &request,
                    SpendScope::Single,
                );
                eprintln!(
                    "ORDINARY {network:?} {branch:?} expiry={expiry}: {:?}",
                    result.as_ref().err()
                );
                if branch == SupportedConsensusBranch::Nu8 && expiry < activation {
                    assert!(
                        matches!(result, Err(SpendError::ConsensusBranchExpiry)),
                        "{network:?} {branch:?} expiry={expiry}: {:?}",
                        result.as_ref().err()
                    );
                } else {
                    assert!(
                        result.is_ok(),
                        "{network:?} {branch:?} expiry={expiry}: {:?}",
                        result.as_ref().err()
                    );
                }
            }
        }
    }
}

#[test]
fn nu8_expiry_outside_the_floor_and_node_maximum_is_refused_before_approval() {
    use zcash_protocol::consensus::{Network, NetworkUpgrade};

    for (network, floor) in [
        (NetworkId::Mainnet, NU8_MAINNET_ACTIVATION_HEIGHT),
        (
            NetworkId::Testnet,
            u32::from(
                Network::TestNetwork
                    .activation_height(NetworkUpgrade::Nu8)
                    .unwrap(),
            ),
        ),
    ] {
        let mut words = [0; 24];
        words[23] = 102;
        let material = VaultDraft::restore_for_network(&words, network)
            .unwrap()
            .complete_restore()
            .unwrap();
        let export = material.account_export().unwrap();
        let account =
            vizor_vault_core::signing_account::SigningAccountContext::from_account_export(&export)
                .unwrap();
        let identity = material.process_viewing_identity().unwrap();
        let policy = SpendPolicy::provisional_exact(network, SupportedConsensusBranch::Nu8);
        for (name, funding, destination) in [
            (
                "transparent-to-transparent-v6",
                Funding::Transparent,
                Destination::Transparent,
            ),
            (
                "orchard-to-external-ironwood-v6",
                Funding::Orchard,
                Destination::ExternalIronwood,
            ),
        ] {
            for expiry in [0, floor - 1, 500_000_000] {
                let label = format!("{network:?}/{name}/expiry={expiry}");
                let original = produce_with_expiry(
                    network,
                    SupportedConsensusBranch::Nu8,
                    funding,
                    destination,
                    Some(TxVersion::V6),
                    Some(expiry),
                );
                assert_eq!(*original.global().expiry_height(), expiry);
                assert_eq!(*original.global().consensus_branch_id(), 0x42e1_3092);
                let request = round(network, export.account_commitment, &original);
                // Parse: the request survives its wire encoding unchanged.
                let request = SigningRoundRequest::decode(&request.encode().unwrap()).unwrap();
                let core = account.validate_member(
                    policy,
                    request.children()[0].request(),
                    SpendScope::Single,
                );
                // Zero and above the node maximum are out of range; below NU8 is too early.
                let (core_expected, review_expected) = if expiry == floor - 1 {
                    (
                        SpendError::ConsensusBranchExpiry,
                        SigningRoundPrepareError::ConsensusBranchExpiry,
                    )
                } else {
                    (
                        SpendError::ExpiryOutOfRange,
                        SigningRoundPrepareError::ExpiryOutOfRange,
                    )
                };
                assert!(
                    core.as_ref().err() == Some(&core_expected),
                    "{label}: core {:?}",
                    core.err()
                );
                let review = identity.prepare_signing_request(
                    policy,
                    request,
                    SigningRoundLimits::for_signing_request().unwrap(),
                );
                assert!(
                    review.as_ref().err() == Some(&review_expected),
                    "{label}: review {:?}",
                    review.err()
                );
                eprintln!("NU8-EXPIRY {label}: refused at review {review_expected:?}");
            }
            // floor + 170, then the Builder's own NU8-era expiry.
            for expiry in [Some(floor + 170), None] {
                let original = produce_with_expiry(
                    network,
                    SupportedConsensusBranch::Nu8,
                    funding,
                    destination,
                    Some(TxVersion::V6),
                    expiry,
                );
                let actual = *original.global().expiry_height();
                assert!(actual >= floor && actual <= 499_999_999);
                let signed =
                    vizor_vault_test_host::nu8_export::sign_prove_extract(network, &original, None)
                        .unwrap_or_else(|e| panic!("{network:?}/{name}/expiry={actual}: {e:#}"));
                eprintln!(
                    "NU8-EXPIRY {network:?}/{name}/expiry={actual}: signed and extracted pools={:?}",
                    signed.signature_pools
                );
            }
        }
    }
}
