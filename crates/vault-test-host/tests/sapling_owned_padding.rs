//! Public producer cases for Sapling signing, payment admission, owned padding
//! and upstream-standard builder padding.

use std::{env, fs};

use incrementalmerkletree::Retention;
use orchard::keys::{FullViewingKey, Scope, SpendingKey};
use pczt::{
    Pczt,
    roles::{creator::Creator, io_finalizer::IoFinalizer, updater::Updater, verifier::Verifier},
};
use rand::{SeedableRng, rngs::StdRng};
use sapling::{Node, Note, Rseed, value::NoteValue, zip32::DiversifiableFullViewingKey};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use shardtree::{ShardTree, store::memory::MemoryShardStore};
use vault_core::{spend::ReviewPool, spend::SpendError, spend::SpendPolicy};
use vault_protocol::{NetworkId, RequestId, SigningRequest};
use vault_store::native_vault::VaultDraft;
use vault_test_host::fixture::{
    SYNTHETIC_VAULT_SEED, signer_view_bytes, synthetic_nu6_3_target_height,
};
use zcash_client_backend::fees::StandardFeeRule;
use zcash_note_encryption::try_note_decryption;
use zcash_primitives::transaction::builder::{BuildConfig, Builder, BundlePadding};
use zcash_protocol::{
    consensus::{Network, NetworkConstants, Parameters},
    memo::MemoBytes,
    value::Zatoshis,
};

const INPUT: u64 = 1_000_000;
const FEE: u64 = 20_000;

fn keys(network: Network) -> (DiversifiableFullViewingKey, FullViewingKey) {
    let coin = network.network_type().coin_type();
    let sapling = zcash_keys::keys::sapling::spending_key(
        &SYNTHETIC_VAULT_SEED,
        coin,
        zip32::AccountId::ZERO,
    )
    .to_diversifiable_full_viewing_key();
    let orchard = FullViewingKey::from(
        &SpendingKey::from_zip32_seed(&SYNTHETIC_VAULT_SEED, coin, zip32::AccountId::ZERO).unwrap(),
    );
    (sapling, orchard)
}

#[derive(Clone, Copy)]
enum OutputCase {
    Owned,
    Recoverable,
    ForeignSapling,
    ForeignSaplingPositive,
    /// Owned padding plus a third, foreign zero output: beyond the minimum.
    ForeignSaplingThird,
    /// A foreign zero output whose outgoing key reveals a text memo.
    ForeignSaplingMemo,
    /// Upstream padding beside one real owned Sapling change output.
    SaplingChange,
    ForeignIronwood,
    ForeignIronwoodZero,
    OpaqueIronwoodZero,
    Transparent,
    TransparentZero,
    Tex,
    ZeroSpendRandomizer,
}

fn build(network: NetworkId, scope: Scope, own_padding: bool) -> Pczt {
    build_outputs(network, scope, own_padding, OutputCase::Owned)
}

fn build_outputs(network: NetworkId, scope: Scope, own_padding: bool, outputs: OutputCase) -> Pczt {
    build_with_rng(network, scope, own_padding, outputs, 0x61)
}

fn build_with_rng(
    network: NetworkId,
    scope: Scope,
    own_padding: bool,
    outputs: OutputCase,
    rng_tag: u8,
) -> Pczt {
    let params = match network {
        NetworkId::Mainnet => Network::MainNetwork,
        NetworkId::Testnet => Network::TestNetwork,
    };
    let target = synthetic_nu6_3_target_height(network).unwrap();
    let (sapling, orchard) = keys(params);
    let (fvk, recipient) = match scope {
        Scope::External => (sapling.fvk().clone(), sapling.default_address().1),
        Scope::Internal => (sapling.to_internal_fvk(), sapling.change_address().1),
    };
    // A public synthetic note and real Merkle witness, not a chain receipt.
    let note = Note::from_parts(
        recipient,
        NoteValue::from_raw(INPUT),
        Rseed::AfterZip212([0x62; 32]),
    );
    let leaf = Node::from_cmu(&note.cmu());
    let mut tree = ShardTree::<_, 32, 16>::new(MemoryShardStore::<Node, u32>::empty(), 100);
    tree.append(leaf, Retention::Marked).unwrap();
    tree.checkpoint(target - 1).unwrap();
    let witness = tree
        .witness_at_checkpoint_depth(0.into(), 0)
        .unwrap()
        .unwrap();
    let anchor = witness.root(leaf).into();
    let mut builder = Builder::new(
        params,
        target.into(),
        BuildConfig::Standard {
            sapling_anchor: Some(anchor),
            orchard_anchor: None,
            ironwood_anchor: Some(orchard::Anchor::empty_tree()),
            orchard_padding: BundlePadding::DEFAULT,
            ironwood_padding: BundlePadding::DEFAULT,
        },
    );
    builder
        .add_sapling_spend::<StandardFeeRule>(fvk, note, witness)
        .unwrap();
    if own_padding {
        // Fill Sapling's actual two-output minimum through public producer APIs.
        let first = if matches!(
            outputs,
            OutputCase::ForeignSapling
                | OutputCase::ForeignSaplingPositive
                | OutputCase::ForeignSaplingThird
                | OutputCase::ForeignSaplingMemo
        ) {
            zcash_keys::keys::sapling::spending_key(
                &[0x94; 64],
                params.network_type().coin_type(),
                zip32::AccountId::ZERO,
            )
            .to_diversifiable_full_viewing_key()
            .default_address()
            .1
        } else {
            sapling.default_address().1
        };
        let mut addresses = vec![first, sapling.change_address().1];
        if matches!(outputs, OutputCase::ForeignSaplingThird) {
            addresses.push(sapling.default_address().1);
        }
        for (i, address) in addresses.into_iter().enumerate() {
            let memo = if i == 0 && matches!(outputs, OutputCase::ForeignSaplingMemo) {
                MemoBytes::from_bytes(b"synthetic").unwrap()
            } else {
                MemoBytes::empty()
            };
            builder
                .add_sapling_output::<StandardFeeRule>(
                    matches!(
                        outputs,
                        OutputCase::Recoverable | OutputCase::ForeignSaplingMemo
                    )
                    .then_some(sapling.fvk().ovk),
                    address,
                    Zatoshis::from_u64(
                        if i == 0 && matches!(outputs, OutputCase::ForeignSaplingPositive) {
                            10_000
                        } else {
                            0
                        },
                    )
                    .unwrap(),
                    memo,
                )
                .unwrap();
        }
    } else if matches!(outputs, OutputCase::SaplingChange) {
        // One real output; the builder adds one random-address dummy.
        builder
            .add_sapling_output::<StandardFeeRule>(
                None,
                sapling.change_address().1,
                Zatoshis::from_u64(10_000).unwrap(),
                MemoBytes::empty(),
            )
            .unwrap();
    }
    let foreign_ironwood = FullViewingKey::from(
        &SpendingKey::from_zip32_seed(
            &[0x95; 64],
            params.network_type().coin_type(),
            zip32::AccountId::ZERO,
        )
        .unwrap(),
    )
    .address_at(0u32, Scope::External);
    let ironwood_recipient = if matches!(outputs, OutputCase::ForeignIronwood) {
        foreign_ironwood
    } else {
        orchard.address_at(0u32, Scope::Internal)
    };
    let has_transparent = matches!(
        outputs,
        OutputCase::Transparent | OutputCase::TransparentZero | OutputCase::Tex
    );
    let transparent_value = u64::from(matches!(outputs, OutputCase::Transparent | OutputCase::Tex));
    if has_transparent {
        builder
            .add_transparent_output(
                &transparent::address::TransparentAddress::PublicKeyHash([0x96; 20]),
                Zatoshis::from_u64(transparent_value).unwrap(),
            )
            .unwrap();
    }
    builder
        .add_ironwood_output::<StandardFeeRule>(
            None,
            ironwood_recipient,
            Zatoshis::from_u64(
                INPUT
                    - FEE
                    - transparent_value
                    - if has_transparent { 5_000 } else { 0 }
                    - if matches!(
                        outputs,
                        OutputCase::ForeignSaplingPositive | OutputCase::SaplingChange
                    ) {
                        10_000
                    } else {
                        0
                    }
                    // A third Sapling output is one more ZIP 317 logical action.
                    - if matches!(outputs, OutputCase::ForeignSaplingThird) {
                        5_000
                    } else {
                        0
                    },
            )
            .unwrap(),
            MemoBytes::empty(),
        )
        .unwrap();
    if own_padding {
        builder
            .add_ironwood_output::<StandardFeeRule>(
                None,
                if matches!(outputs, OutputCase::ForeignIronwoodZero) {
                    foreign_ironwood
                } else {
                    orchard.address_at(1u32, Scope::External)
                },
                Zatoshis::ZERO,
                MemoBytes::empty(),
            )
            .unwrap();
    }
    let built = builder
        .build_for_pczt(StdRng::from_seed([rng_tag; 32]), &StandardFeeRule::Zip317)
        .unwrap();
    let created = Creator::build_from_parts(built.pczt_parts).unwrap();
    let external_indices: Vec<_> = created
        .ironwood()
        .actions()
        .iter()
        .enumerate()
        .filter_map(|(i, a)| {
            (a.output().recipient() == &Some(foreign_ironwood.to_raw_address_bytes())).then_some(i)
        })
        .collect();
    let address = zcash_keys::address::UnifiedAddress::from_receivers(
        Some(foreign_ironwood),
        None,
        None,
        None,
        None,
    )
    .unwrap()
    .encode(&params);
    let updated = Updater::new(created)
        .update_ironwood_with(|mut bundle| {
            for i in external_indices {
                bundle.update_action_with(i, |mut action| {
                    action.set_output_user_address(address.clone());
                    Ok(())
                })?;
            }
            Ok(())
        })
        .unwrap()
        .update_transparent_with(|mut bundle| {
            if has_transparent {
                bundle.update_output_with(0, |mut output| {
                    let address = if matches!(outputs, OutputCase::Tex) {
                        zcash_keys::address::Address::Tex([0x96; 20])
                    } else {
                        zcash_keys::address::Address::Transparent(
                            transparent::address::TransparentAddress::PublicKeyHash([0x96; 20]),
                        )
                    };
                    output.set_user_address(address.encode(&params));
                    Ok(())
                })?;
            }
            Ok(())
        })
        .unwrap()
        .finish();
    let updated = if matches!(outputs, OutputCase::OpaqueIronwoodZero) {
        altered(updated, |wire| {
            let output = wire["ironwood"]["actions"]
                .as_array_mut()
                .unwrap()
                .iter_mut()
                .find(|action| action["output"]["value"] == 0)
                .unwrap();
            output["output"]["enc_ciphertext"] = json!({"Encrypted": vec![0x42u8; 580]});
        })
    } else {
        updated
    };
    let updated = if matches!(outputs, OutputCase::ZeroSpendRandomizer) {
        let rk = match scope {
            Scope::External => sapling.fvk().vk.ak.to_bytes(),
            Scope::Internal => sapling.to_internal_fvk().vk.ak.to_bytes(),
        };
        altered(updated, |wire| {
            wire["sapling"]["spends"][0]["alpha"] = json!(vec![0u8; 32]);
            wire["sapling"]["spends"][0]["rk"] = json!(rk);
        })
    } else {
        updated
    };
    IoFinalizer::new(updated).finalize_io().unwrap()
}

fn inspect(pczt: Pczt, network: NetworkId, scope: Scope) -> Value {
    let sighash = pczt::roles::signer::Signer::new(pczt.clone())
        .unwrap()
        .shielded_sighash();
    let params = match network {
        NetworkId::Mainnet => Network::MainNetwork,
        NetworkId::Testnet => Network::TestNetwork,
    };
    let (dfvk, orchard) = keys(params);
    let scoped = match scope {
        Scope::External => dfvk.fvk().clone(),
        Scope::Internal => dfvk.to_internal_fvk(),
    };
    let mut sapling_zero_outputs = 0;
    let mut ironwood_zero_outputs = 0;
    let mut ironwood_total = 0;
    let verifier = Verifier::new(pczt)
        .with_sapling::<String, _>(|bundle| {
            assert_eq!(bundle.spends().len(), 1);
            assert_eq!(bundle.outputs().len(), 2);
            let spend = &bundle.spends()[0];
            assert_eq!(spend.value().unwrap().inner(), INPUT);
            assert!(spend.proof_generation_key().is_none());
            assert!(spend.spend_auth_sig().is_none());
            assert!(spend.dummy_ask().is_none());
            spend.verify_cv().unwrap();
            spend.verify_nullifier(Some(&scoped)).unwrap();
            spend.verify_rk(Some(&scoped)).unwrap();
            for output in bundle.outputs() {
                output.verify_cv().unwrap();
                output.verify_note_commitment().unwrap();
                let recipient = output.recipient().unwrap();
                assert!(
                    dfvk.diversified_address(*recipient.diversifier()) == Some(recipient)
                        || dfvk.diversified_change_address(*recipient.diversifier())
                            == Some(recipient)
                );
                assert_eq!(output.value().unwrap().inner(), 0);
                assert!(output.rseed().is_some());
                // Reuse the actual ciphertext; the descriptor's proof is not
                // consulted by note decryption and makes no proof claim.
                let description = sapling::bundle::OutputDescription::from_parts(
                    output.cv().clone(),
                    *output.cmu(),
                    output.ephemeral_key().clone(),
                    *output.enc_ciphertext(),
                    *output.out_ciphertext(),
                    (),
                );
                let domain = sapling::note_encryption::SaplingDomain::new(
                    sapling::note_encryption::Zip212Enforcement::On,
                );
                let (note, address, memo) = [zip32::Scope::External, zip32::Scope::Internal]
                    .into_iter()
                    .find_map(|scope| {
                        let ivk =
                            sapling::keys::PreparedIncomingViewingKey::new(&dfvk.to_ivk(scope));
                        try_note_decryption(&domain, &ivk, &description)
                    })
                    .expect("owned Sapling output ciphertext");
                assert_eq!(note.value().inner(), 0);
                assert_eq!(address, recipient);
                assert_eq!(memo, MemoBytes::empty().into_bytes());
                sapling_zero_outputs += 1;
            }
            Ok(())
        })
        .unwrap();
    let verifier = verifier
        .with_ironwood::<String, _>(|bundle| {
            assert_eq!(bundle.actions().len(), 2);
            for action in bundle.actions() {
                let spend = action.spend();
                assert_eq!(spend.value().unwrap().inner(), 0);
                assert!(spend.dummy_sk().is_none());
                spend.verify_nullifier(None).unwrap();
                spend.verify_rk(None).unwrap();
                spend
                    .rk()
                    .verify(&sighash, spend.spend_auth_sig().as_ref().unwrap())
                    .unwrap();
                action.verify_cv_net().unwrap();
                action
                    .output()
                    .verify_note_commitment(action.spend())
                    .unwrap();
                let output = action.output();
                let recipient = output.recipient().unwrap();
                let owned_scope = orchard.scope_for_address(&recipient).unwrap();
                let value = output.value().unwrap().inner();
                let domain = orchard::note_encryption::IronwoodDomain::for_pczt_action(action);
                let (note, address, memo) =
                    try_note_decryption(&domain, &orchard.to_ivk(owned_scope).prepare(), action)
                        .expect("owned Ironwood output ciphertext");
                assert_eq!(note.value().inner(), value);
                assert_eq!(address, recipient);
                assert_eq!(memo, MemoBytes::empty().into_bytes());
                ironwood_total += value;
                ironwood_zero_outputs += usize::from(value == 0);
                assert!(output.rseed().is_some());
            }
            Ok(())
        })
        .unwrap();
    let pczt = verifier.finish();
    assert!(pczt.transparent().outputs().is_empty());
    assert!(pczt.orchard().actions().is_empty());
    assert_eq!(ironwood_total, INPUT - FEE);
    assert_eq!(sapling_zero_outputs, 2);
    assert_eq!(ironwood_zero_outputs, 1);
    json!({"saplingSpends":1,"saplingOutputs":2,"saplingOwnedZeroOutputs":sapling_zero_outputs,
        "ironwoodActions":2,"ironwoodOwnedZeroOutputs":ironwood_zero_outputs,
        "saplingInputZat":INPUT,"saplingOutputZat":0,"ironwoodOutputZat":ironwood_total,"feeZat":FEE,
        "realSpendProofKeyPresent":false,"proofStatus":"not generated",
        "vaultSpendSignatureStatus":"not generated","producerPaddingSignatures":2})
}

#[test]
fn actual_producer_retains_owned_padding_and_unsigned_sapling_spends() {
    let output_root = env::var_os("VAULT_SAPLING_PADDING_OUTPUT").map(std::path::PathBuf::from);
    if let Some(root) = &output_root {
        assert!(!root.exists(), "producer evidence output must be fresh");
        fs::create_dir_all(root).unwrap();
    }
    let mut inventory = Vec::new();
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        for scope in [Scope::External, Scope::Internal] {
            let pczt = build(network, scope, true);
            let bytes = pczt.serialize().unwrap();
            assert_eq!(Pczt::parse(&bytes).unwrap().serialize().unwrap(), bytes);
            let facts = inspect(Pczt::parse(&bytes).unwrap(), network, scope);
            let compact = signer_view_bytes(&bytes).unwrap();
            assert_eq!(
                inspect(Pczt::parse(&compact).unwrap(), network, scope),
                facts
            );
            let mut words = [0; 24];
            words[23] = 102;
            let export = VaultDraft::restore_for_network(&words, network)
                .unwrap()
                .complete_restore()
                .unwrap()
                .account_export()
                .unwrap();
            let params = if network == NetworkId::Mainnet {
                Network::MainNetwork
            } else {
                Network::TestNetwork
            };
            let decoded =
                zcash_keys::keys::UnifiedFullViewingKey::decode(&params, &export.canonical_ufvk)
                    .unwrap();
            let (sapling, orchard) = keys(params);
            assert_eq!(decoded.sapling().unwrap().to_bytes(), sapling.to_bytes());
            assert_eq!(decoded.orchard(), Some(&orchard));
            let request = SigningRequest::new(
                RequestId::new([0x71; 32]),
                network,
                export.account_commitment,
                compact.clone(),
            )
            .unwrap();
            vault_test_host::round_fixture::single_request(request).unwrap();
            let label = format!(
                "{}-{}",
                if network == NetworkId::Mainnet {
                    "mainnet"
                } else {
                    "testnet"
                },
                if scope == Scope::External {
                    "external"
                } else {
                    "internal"
                }
            );
            if let Some(root) = &output_root {
                let directory = root.join(&label);
                fs::create_dir_all(&directory).unwrap();
                fs::write(directory.join("original.pczt"), &bytes).unwrap();
                fs::write(directory.join("signer.pczt"), &compact).unwrap();
            }
            inventory.push(
                json!({"case":label,"facts":facts,"originalBytes":bytes.len(),
                "originalSha256":hex::encode(Sha256::digest(&bytes)),"signerBytes":compact.len(),
                "signerSha256":hex::encode(Sha256::digest(&compact))}),
            );
        }
    }
    if let Some(root) = &output_root {
        fs::write(
            root.join("manifest.json"),
            serde_json::to_vec_pretty(&inventory).unwrap(),
        )
        .unwrap();
    }
}

#[test]
fn automatic_random_padding_is_not_owned_padding() {
    let pczt = build(NetworkId::Testnet, Scope::External, false);
    let mut incomplete_or_foreign = 0;
    let (dfvk, _) = keys(Network::TestNetwork);
    Verifier::new(pczt)
        .with_sapling::<String, _>(|bundle| {
            for output in bundle.outputs() {
                let owned = output.recipient().is_some_and(|recipient| {
                    dfvk.diversified_address(*recipient.diversifier()) == Some(recipient)
                        || dfvk.diversified_change_address(*recipient.diversifier())
                            == Some(recipient)
                });
                incomplete_or_foreign += usize::from(!owned);
            }
            Ok(())
        })
        .unwrap();
    assert_eq!(incomplete_or_foreign, 2);
}

#[test]
fn self_only_sapling_facts_validate_without_any_spending_key() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let mut words = [0; 24];
        words[23] = 102;
        let export = VaultDraft::restore_for_network(&words, network)
            .unwrap()
            .complete_restore()
            .unwrap()
            .account_export()
            .unwrap();
        for scope in [Scope::External, Scope::Internal] {
            let pczt = build(network, scope, true);
            let request = SigningRequest::new(
                RequestId::new([0x72; 32]),
                network,
                export.account_commitment,
                signer_view_bytes(&pczt.serialize().unwrap()).unwrap(),
            )
            .unwrap();
            let validated =
                vault_core::signing_account::SigningAccountContext::from_account_export(&export)
                    .unwrap()
                    .validate_member(
                        SpendPolicy::provisional(network),
                        &request,
                        vault_core::spend::SpendScope::Single,
                    )
                    .unwrap();
            assert_eq!(validated.review().fee_zat, FEE);
            assert!(
                validated
                    .review()
                    .inputs
                    .iter()
                    .any(|input| input.pool == vault_core::spend::ReviewPool::Sapling
                        && input.value_zat == INPUT)
            );
        }
    }
}

fn altered(pczt: Pczt, change: impl FnOnce(&mut Value)) -> Pczt {
    let wire = pczt::v2::Pczt::try_from(pczt).unwrap();
    let mut json = serde_json::to_value(wire).unwrap();
    change(&mut json);
    let wire: pczt::v2::Pczt = serde_json::from_value(json).unwrap();
    Pczt::parse(&wire.serialize()).unwrap()
}

fn validate_public(pczt: Pczt) -> Result<vault_core::spend::ValidatedSpend, SpendError> {
    validate_public_bytes(signer_view_bytes(&pczt.serialize().unwrap()).unwrap())
}

fn validate_public_bytes(bytes: Vec<u8>) -> Result<vault_core::spend::ValidatedSpend, SpendError> {
    let mut words = [0; 24];
    words[23] = 102;
    let export = VaultDraft::restore_for_network(&words, NetworkId::Testnet)
        .unwrap()
        .complete_restore()
        .unwrap()
        .account_export()
        .unwrap();
    let request = SigningRequest::new(
        RequestId::new([0x73; 32]),
        NetworkId::Testnet,
        export.account_commitment,
        bytes,
    )
    .unwrap();
    vault_core::signing_account::SigningAccountContext::from_account_export(&export)
        .unwrap()
        .validate_member(
            SpendPolicy::provisional(NetworkId::Testnet),
            &request,
            vault_core::spend::SpendScope::Single,
        )
}

#[test]
fn sapling_validation_refuses_missing_or_changed_input_facts() {
    for field in ["recipient", "value", "rseed", "witness", "alpha", "rcv"] {
        let pczt = altered(build(NetworkId::Testnet, Scope::External, true), |json| {
            json["sapling"]["spends"][0][field] = Value::Null;
        });
        assert!(validate_public(pczt).is_err(), "missing {field}");
    }
    for field in ["nullifier", "rk", "cv"] {
        let pczt = altered(build(NetworkId::Testnet, Scope::External, true), |json| {
            // Substitute a different well-formed value from another genuine
            // producer run, rather than relying on point parse rejection.
            let other = build_with_rng(
                NetworkId::Testnet,
                Scope::Internal,
                true,
                OutputCase::Owned,
                0x62,
            );
            let other = serde_json::to_value(pczt::v2::Pczt::try_from(other).unwrap()).unwrap();
            assert_ne!(
                json["sapling"]["spends"][0][field], other["sapling"]["spends"][0][field],
                "mutation must change {field}"
            );
            json["sapling"]["spends"][0][field] = other["sapling"]["spends"][0][field].clone();
        });
        assert!(validate_public(pczt).is_err(), "changed {field}");
    }
}

#[test]
fn sapling_real_spend_requires_nonzero_randomizer_in_both_scopes() {
    for scope in [Scope::External, Scope::Internal] {
        validate_public(build(NetworkId::Testnet, scope, true)).unwrap();
        let zero = build_outputs(
            NetworkId::Testnet,
            scope,
            true,
            OutputCase::ZeroSpendRandomizer,
        );
        let (dfvk, _) = keys(Network::TestNetwork);
        let fvk = match scope {
            Scope::External => dfvk.fvk().clone(),
            Scope::Internal => dfvk.to_internal_fvk(),
        };
        Verifier::new(zero.clone())
            .with_sapling::<(), _>(|bundle| {
                bundle.spends()[0].verify_rk(Some(&fvk)).unwrap();
                Ok(())
            })
            .unwrap();
        assert!(
            matches!(validate_public(zero), Err(SpendError::InvalidCommitment(reason)) if reason == "zero spend randomizer")
        );
    }
}

fn opaque_count(validated: &vault_core::spend::ValidatedSpend, pool: ReviewPool) -> Option<u32> {
    validated
        .review()
        .opaque_zero_outputs
        .iter()
        .find(|opaque| opaque.pool == pool)
        .map(|opaque| opaque.count)
}

#[test]
fn upstream_builder_padding_is_admitted_as_opaque_zero_outputs() {
    for scope in [Scope::External, Scope::Internal] {
        // Two random-address Sapling dummies and one Ironwood dummy action.
        let automatic = validate_public(build(NetworkId::Testnet, scope, false)).unwrap();
        assert_eq!(opaque_count(&automatic, ReviewPool::Sapling), Some(2));
        assert_eq!(opaque_count(&automatic, ReviewPool::Ironwood), Some(1));
        assert!(
            !automatic
                .review()
                .outputs
                .iter()
                .any(|output| output.pool == ReviewPool::Sapling)
        );
        assert_eq!(automatic.review().fee_zat, FEE);
        // One real owned change output beside one dummy.
        let change = validate_public(build_outputs(
            NetworkId::Testnet,
            scope,
            false,
            OutputCase::SaplingChange,
        ))
        .unwrap();
        assert_eq!(opaque_count(&change, ReviewPool::Sapling), Some(1));
        let listed: Vec<_> = change
            .review()
            .outputs
            .iter()
            .filter(|output| output.pool == ReviewPool::Sapling)
            .collect();
        assert_eq!(listed.len(), 1);
        assert_eq!(listed[0].amount_zat, 10_000);
        assert_eq!(listed[0].role, vault_core::spend::OutputRole::OwnedInternal);
        // Owned padding remains admitted with no opaque Sapling count.
        let owned = validate_public(build(NetworkId::Testnet, scope, true)).unwrap();
        assert_eq!(opaque_count(&owned, ReviewPool::Sapling), None);
    }
}

#[test]
fn foreign_sapling_padding_with_nonzero_value_or_extra_shape_is_refused() {
    let automatic = build(NetworkId::Testnet, Scope::External, false);
    let (dfvk, _) = keys(Network::TestNetwork);
    let mut foreign = Vec::new();
    let mut foreign_address = None;
    Verifier::new(automatic.clone())
        .with_sapling::<(), _>(|bundle| {
            for (index, output) in bundle.outputs().iter().enumerate() {
                let recipient = output.recipient().unwrap();
                if dfvk.diversified_address(*recipient.diversifier()) != Some(recipient)
                    && dfvk.diversified_change_address(*recipient.diversifier()) != Some(recipient)
                {
                    foreign.push(index);
                    foreign_address.get_or_insert(
                        zcash_keys::address::Address::Sapling(Box::new(recipient))
                            .encode(&Network::TestNetwork),
                    );
                }
            }
            Ok(())
        })
        .unwrap();
    assert_eq!(foreign.len(), 2);
    let invalid = SpendError::InvalidCommitment("invalid Sapling note facts".to_owned());
    // A claimed nonzero value disagrees with the zero-value commitments.
    for value in [1u64, 10_000] {
        let changed = altered(automatic.clone(), |json| {
            json["sapling"]["outputs"][foreign[0]]["value"] = json!(value);
        });
        assert_eq!(validate_public(changed).err().unwrap(), invalid);
    }
    // Upstream padding declares no recipient, even its own canonical one.
    let declared = altered(automatic.clone(), |json| {
        json["sapling"]["outputs"][foreign[0]]["user_address"] = json!(foreign_address);
    });
    assert_eq!(validate_public(declared).err().unwrap(), invalid);
    // Padding only fills the builder's two-output minimum.
    assert_eq!(
        validate_public(build_outputs(
            NetworkId::Testnet,
            Scope::External,
            true,
            OutputCase::ForeignSaplingThird,
        ))
        .err()
        .unwrap(),
        invalid
    );
}

#[test]
fn foreign_sapling_padding_must_recover_to_an_empty_memo() {
    let original = build_outputs(
        NetworkId::Testnet,
        Scope::External,
        true,
        OutputCase::ForeignSaplingMemo,
    );
    let (dfvk, _) = keys(Network::TestNetwork);
    let mut ocks = Vec::new();
    Verifier::new(original.clone())
        .with_sapling::<(), _>(|bundle| {
            for output in bundle.outputs() {
                ocks.push(
                    sapling::note_encryption::prf_ock(
                        &dfvk.fvk().ovk,
                        output.cv(),
                        &output.cmu().to_bytes(),
                        output.ephemeral_key(),
                    )
                    .0,
                );
            }
            Ok(())
        })
        .unwrap();
    // The explicit recipient and rseed recover the text memo without a key.
    let invalid = SpendError::InvalidCommitment("invalid Sapling note facts".to_owned());
    assert_eq!(validate_public(original.clone()).err().unwrap(), invalid);
    // Upstream padding whose ciphertext does not decrypt is refused too.
    let automatic = build(NetworkId::Testnet, Scope::External, false);
    let unreadable = altered(automatic, |json| {
        let byte = &mut json["sapling"]["outputs"][0]["enc_ciphertext"][0];
        *byte = json!(byte.as_u64().unwrap() ^ 1);
    });
    assert_eq!(validate_public(unreadable).err().unwrap(), invalid);
    let disclosed = altered(original, |json| {
        for (index, ock) in ocks.iter().enumerate() {
            json["sapling"]["outputs"][index]["ock"] = json!(ock);
        }
    });
    assert_eq!(
        validate_public(disclosed).err().unwrap(),
        SpendError::InvalidCommitment("invalid Sapling note facts".to_owned())
    );
}

/// The schema-1 review CBOR omits opaque counts but binds the request digest
/// and effect hash; padding count and positions are committed through them.
#[test]
fn review_hash_commits_to_padding_count_and_positions() {
    // Sapling to transparent: two builder dummies and no presigned dummy
    // spends, so the same transaction with its padding swapped stays valid.
    let upstream = vault_test_host::sapling_signing_measurement::build_public_upstream(
        NetworkId::Testnet,
        1,
        vault_test_host::sapling_signing_measurement::Destination::Transparent,
        vault_core::SupportedConsensusBranch::Nu6_3,
    )
    .unwrap();
    let base = validate_public(upstream.clone()).unwrap();
    assert_eq!(opaque_count(&base, ReviewPool::Sapling), Some(2));
    let swapped = altered(upstream, |json| {
        json["sapling"]["outputs"]
            .as_array_mut()
            .unwrap()
            .swap(0, 1);
    });
    let swapped = validate_public(swapped).unwrap();
    assert_eq!(opaque_count(&swapped, ReviewPool::Sapling), Some(2));
    assert_eq!(swapped.review().fee_zat, base.review().fee_zat);
    assert_ne!(swapped.request_digest(), base.request_digest());
    assert_ne!(swapped.effect_hash(), base.effect_hash());
    assert_ne!(swapped.review_hash(), base.review_hash());
    // A different padding count is a different transaction and review.
    let one_dummy = validate_public(build_outputs(
        NetworkId::Testnet,
        Scope::External,
        false,
        OutputCase::SaplingChange,
    ))
    .unwrap();
    assert_eq!(opaque_count(&one_dummy, ReviewPool::Sapling), Some(1));
    let two_dummies = validate_public(build(NetworkId::Testnet, Scope::External, false)).unwrap();
    assert_ne!(one_dummy.review_hash(), two_dummies.review_hash());
    // Removing a padding output breaks the binding key: no review exists.
    let removed = altered(build(NetworkId::Testnet, Scope::External, false), |json| {
        json["sapling"]["outputs"].as_array_mut().unwrap().pop();
    });
    assert!(validate_public(removed).is_err());
}

#[test]
fn sapling_validation_refuses_new_sapling_funds() {
    let no_source = altered(build(NetworkId::Testnet, Scope::External, true), |json| {
        json["sapling"]["spends"] = json!([]);
    });
    assert_eq!(
        validate_public(no_source).err().unwrap(),
        SpendError::SaplingNewFunds
    );
}

#[test]
fn sapling_outputs_require_complete_commitment_and_ciphertext_facts() {
    for field in ["recipient", "value", "rseed", "rcv"] {
        let pczt = altered(build(NetworkId::Testnet, Scope::External, true), |json| {
            json["sapling"]["outputs"][0][field] = Value::Null;
        });
        assert!(validate_public(pczt).is_err(), "missing output {field}");
    }
    let pczt = altered(build(NetworkId::Testnet, Scope::External, true), |json| {
        let bytes = json["sapling"]["outputs"][0]["enc_ciphertext"]
            .as_array_mut()
            .unwrap();
        let last = bytes.last_mut().unwrap();
        *last = json!(last.as_u64().unwrap() ^ 1);
    });
    assert!(validate_public(pczt).is_err());
}

#[test]
fn scoped_key_field_has_exact_cost_and_cannot_accompany_non_sapling_signatures() {
    let fixture = vault_store::signing_round_capacity_fixture::signing_round_capacity_fixture(
        vault_store::signing_round_capacity_fixture::SigningRoundCapacityShape::LowIndices,
    );
    let original = fixture.response.encode_sensitive().unwrap();
    assert_eq!(original[0], 0xa6); // Six required fields without key 11.
    for (scopes, expected_bytes) in [(&[0u8][..], 70), (&[1u8][..], 70), (&[0, 1][..], 138)] {
        let mut field = minicbor::Encoder::new(Vec::new());
        field.u8(11).unwrap().array(scopes.len() as u64).unwrap();
        for scope in scopes {
            field
                .array(2)
                .unwrap()
                .u8(*scope)
                .unwrap()
                .bytes(&[0u8; 64])
                .unwrap();
        }
        let field = field.into_writer();
        assert_eq!(field.len(), expected_bytes);
        // Nonsecret size placeholders, not actual proof keys or a valid
        // Sapling response. This ordinary response has no Sapling signature.
        let mut proposed = original.to_vec();
        proposed[0] = 0xa7; // Add key 11 to the six-field map.
        proposed.extend(field);
        assert_eq!(proposed.len(), original.len() + expected_bytes);
        assert!(matches!(
            vault_protocol::signing_round::SigningRoundResponse::decode(&proposed),
            Err(vault_protocol::Error::InvalidSigningRound(
                "Sapling proof-key presence"
            ))
        ));
    }
}

#[test]
fn payment_destinations_keep_sapling_change_owned_and_admit_zero_padding() {
    for scope in [Scope::External, Scope::Internal] {
        let external_sapling = build_outputs(
            NetworkId::Testnet,
            scope,
            true,
            OutputCase::ForeignSaplingPositive,
        );
        assert_eq!(
            validate_public(external_sapling).err().unwrap(),
            SpendError::SaplingExternalRecipient
        );
        let foreign_padding = validate_public(build_outputs(
            NetworkId::Testnet,
            scope,
            true,
            OutputCase::ForeignSapling,
        ))
        .unwrap();
        assert_eq!(opaque_count(&foreign_padding, ReviewPool::Sapling), Some(1));
        // A zero Ironwood output that declares another wallet's address is a
        // recipient, not upstream padding.
        assert!(matches!(
            validate_public(build_outputs(
                NetworkId::Testnet,
                scope,
                true,
                OutputCase::ForeignIronwoodZero
            )),
            Err(SpendError::InvalidCommitment(_))
        ));
        for output in [
            OutputCase::Owned,
            OutputCase::ForeignIronwood,
            OutputCase::Transparent,
        ] {
            let validated =
                validate_public(build_outputs(NetworkId::Testnet, scope, true, output)).unwrap();
            let external: Vec<_> = validated
                .review()
                .outputs
                .iter()
                .filter(|output| {
                    output.role == vault_core::spend::OutputRole::ExternalPayment
                        && output.amount_zat > 0
                })
                .collect();
            assert_eq!(
                external.len(),
                usize::from(!matches!(output, OutputCase::Owned))
            );
            for output in external {
                assert!(matches!(
                    output.pool,
                    vault_core::spend::ReviewPool::Ironwood
                        | vault_core::spend::ReviewPool::Transparent
                ));
            }
        }
        let zero_transparent =
            build_outputs(NetworkId::Testnet, scope, true, OutputCase::TransparentZero);
        assert_eq!(
            validate_public(zero_transparent).err().unwrap(),
            SpendError::SaplingTransparentOutput
        );
        let opaque = build_outputs(
            NetworkId::Testnet,
            scope,
            true,
            OutputCase::OpaqueIronwoodZero,
        );
        let opaque = validate_public(opaque).unwrap();
        assert_eq!(opaque_count(&opaque, ReviewPool::Ironwood), Some(1));
    }
}

#[test]
fn canonical_native_entry_refuses_direct_tex_and_external_sapling() {
    use vault_core::{
        signing_round_verification::SigningRoundLimits,
        signing_round_verification::SigningRoundPrepareError,
    };
    use vault_protocol::{
        logical_manifest::LogicalOperationId,
        signing_round::{SigningRoundRequest, SigningRoundRequestChild},
    };
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        for scope in [Scope::External, Scope::Internal] {
            for (case, expected) in [
                (OutputCase::Tex, SigningRoundPrepareError::Validation),
                (
                    OutputCase::ForeignSaplingPositive,
                    SigningRoundPrepareError::ExternalSaplingRecipient,
                ),
            ] {
                let original = build_outputs(network, scope, true, case);
                let mut words = [0; 24];
                words[23] = 102;
                let material = VaultDraft::restore_for_network(&words, network)
                    .unwrap()
                    .complete_restore()
                    .unwrap();
                let export = material.account_export().unwrap();
                let child = SigningRequest::new(
                    RequestId::new([0x97; 32]),
                    network,
                    export.account_commitment,
                    signer_view_bytes(&original.serialize().unwrap()).unwrap(),
                )
                .unwrap();

                let request = SigningRoundRequest::new(
                    LogicalOperationId::new([0x98; 32]),
                    network,
                    export.account_commitment,
                    vec![SigningRoundRequestChild::new(0, child)],
                )
                .unwrap();
                let identity = material.process_viewing_identity().unwrap();
                let result = identity.prepare_signing_request(
                    SpendPolicy::provisional(network),
                    request,
                    SigningRoundLimits::for_signing_request().unwrap(),
                );
                assert_eq!(result.err().unwrap(), expected);
            }
        }
    }
}

#[test]
fn external_ironwood_review_requires_the_matching_user_address() {
    let original = build_outputs(
        NetworkId::Testnet,
        Scope::External,
        true,
        OutputCase::ForeignIronwood,
    );
    assert!(validate_public(original.clone()).is_ok());
    for missing in [true, false] {
        let changed = altered(original.clone(), |wire| {
            let positive = wire["ironwood"]["actions"]
                .as_array_mut()
                .unwrap()
                .iter_mut()
                .find(|a| a["output"]["value"].as_u64().is_some_and(|v| v > 0))
                .unwrap();
            let wrong = zcash_keys::address::UnifiedAddress::from_receivers(
                Some(
                    keys(Network::TestNetwork)
                        .1
                        .address_at(0u32, Scope::External),
                ),
                None,
                None,
                None,
                None,
            )
            .unwrap()
            .encode(&Network::TestNetwork);
            positive["output"]["user_address"] = if missing { Value::Null } else { json!(wrong) };
        });
        assert!(matches!(
            validate_public(changed),
            Err(SpendError::InvalidCommitment(_))
        ));
    }
}

#[test]
fn no_ot_metadata_can_enter_sapling() {
    let base = build(NetworkId::Testnet, Scope::External, true);
    let changed = pczt::roles::updater::Updater::new(base.clone())
        .update_sapling_with(|mut bundle| {
            bundle.update_spend_with(0, |mut spend| {
                spend.set_proprietary(vault_protocol::one_time_ivk_key().to_owned(), vec![0; 9]);
                Ok(())
            })
        })
        .unwrap()
        .finish();
    assert!(matches!(
        validate_public(changed),
        Err(SpendError::UnsupportedShape(
            "one-time input metadata location"
        ))
    ));
}

#[test]
fn duplicate_sapling_nullifiers_are_rejected() {
    let pczt = altered(build(NetworkId::Testnet, Scope::External, true), |json| {
        let spend = json["sapling"]["spends"][0].clone();
        json["sapling"]["spends"]
            .as_array_mut()
            .unwrap()
            .push(spend);
        json["sapling"]["value_sum"] = json!(2 * INPUT);
        json["sapling"]["bsk"] = Value::Null;
    });
    assert_eq!(
        validate_public(pczt).err().unwrap(),
        SpendError::DuplicateInput
    );
}

#[test]
fn disclosed_outgoing_key_authenticates_the_sapling_outgoing_ciphertext() {
    let original = build_outputs(
        NetworkId::Testnet,
        Scope::External,
        true,
        OutputCase::Recoverable,
    );
    let (dfvk, _) = keys(Network::TestNetwork);
    let mut ocks = Vec::new();
    Verifier::new(original.clone())
        .with_sapling::<(), _>(|bundle| {
            for output in bundle.outputs() {
                assert!(
                    output.ock().is_none(),
                    "producer does not currently save ock"
                );
                ocks.push(
                    sapling::note_encryption::prf_ock(
                        &dfvk.fvk().ovk,
                        output.cv(),
                        &output.cmu().to_bytes(),
                        output.ephemeral_key(),
                    )
                    .0,
                );
            }
            Ok(())
        })
        .unwrap();
    let disclosed = altered(original.clone(), |json| {
        for (index, ock) in ocks.iter().enumerate() {
            json["sapling"]["outputs"][index]["ock"] = json!(ock);
        }
    });
    validate_public(disclosed.clone()).unwrap();
    for field in ["ock", "out_ciphertext"] {
        let changed = altered(disclosed.clone(), |json| {
            let byte = &mut json["sapling"]["outputs"][0][field][0];
            *byte = json!(byte.as_u64().unwrap() ^ 1);
        });
        assert!(validate_public(changed).is_err(), "changed {field}");
    }
    validate_public(original).unwrap();
}

#[test]
fn sapling_user_address_must_be_canonical_and_match_the_actual_receiver() {
    let original = build(NetworkId::Testnet, Scope::External, true);
    let recipient =
        sapling::PaymentAddress::from_bytes(&original.sapling().outputs()[0].recipient().unwrap())
            .unwrap();
    let address =
        zcash_keys::address::Address::Sapling(Box::new(recipient)).encode(&Network::TestNetwork);
    let matching = pczt::roles::updater::Updater::new(original.clone())
        .update_sapling_with(|mut bundle| {
            bundle.update_output_with(0, |mut output| {
                output.set_user_address(address.clone());
                Ok(())
            })
        })
        .unwrap()
        .finish();
    validate_public(matching).unwrap();
    let noncanonical = pczt::roles::updater::Updater::new(original)
        .update_sapling_with(|mut bundle| {
            bundle.update_output_with(0, |mut output| {
                output.set_user_address(address.to_uppercase());
                Ok(())
            })
        })
        .unwrap()
        .finish();
    assert!(validate_public(noncanonical).is_err());
}

#[test]
fn native_round_projects_and_signs_exact_scoped_responses_before_key_application() {
    use vault_core::{
        signing_account::SigningAccountContext, signing_round_verification::SigningRoundLimits,
        signing_round_verification::prepare_request,
    };
    use vault_protocol::{
        SaplingProofKeyScope, ScopedSaplingProofKey,
        logical_manifest::LogicalOperationId,
        signing_round::{
            SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse,
            SigningRoundResponseItem,
        },
    };
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        for input_scopes in [
            &[Scope::External][..],
            &[Scope::Internal][..],
            &[Scope::External, Scope::Internal][..],
        ] {
            let mut words = [0; 24];
            words[23] = 102;
            let material = VaultDraft::restore_for_network(&words, network)
                .unwrap()
                .complete_restore()
                .unwrap();
            let export = material.account_export().unwrap();
            let identity = material.process_viewing_identity().unwrap();
            let account = SigningAccountContext::from_account_export(&export).unwrap();
            let requests: Vec<_> = input_scopes
                .iter()
                .enumerate()
                .map(|(index, scope)| {
                    let pczt = build_with_rng(
                        network,
                        *scope,
                        true,
                        OutputCase::Owned,
                        0x81 + index as u8,
                    );
                    SigningRequest::new(
                        RequestId::new([index as u8 + 1; 32]),
                        network,
                        export.account_commitment,
                        signer_view_bytes(&pczt.serialize().unwrap()).unwrap(),
                    )
                    .unwrap()
                })
                .collect();

            let request = SigningRoundRequest::new(
                LogicalOperationId::new([0x91; 32]),
                network,
                export.account_commitment,
                requests
                    .iter()
                    .enumerate()
                    .map(|(index, request)| {
                        SigningRoundRequestChild::new(index as u32, request.clone())
                    })
                    .collect(),
            )
            .unwrap();
            let limits = SigningRoundLimits::for_signing_request().unwrap();
            let prepared = identity
                .prepare_signing_request(SpendPolicy::provisional(network), request.clone(), limits)
                .unwrap();
            assert_eq!(prepared.review().fee_zat(), FEE * requests.len() as u64);
            assert_eq!(
                prepared.review().total_leaving_zat(),
                FEE * requests.len() as u64
            );
            assert!(
                prepared
                    .review()
                    .pools()
                    .iter()
                    .any(|pool| pool.pool() == vault_protocol::PoolId::Sapling)
            );
            let projections: Vec<_> = [400, 200, 100]
                .into_iter()
                .map(|piece| (piece, prepared.response_projection(piece).unwrap()))
                .collect();
            let observed = prepared.review().binding();
            let operation = prepared.approve(observed).unwrap();
            let lease = *operation.lease_bytes();
            let completed = material.finish_signing_round(operation, &lease).unwrap();
            let response = completed.response();
            assert_eq!(response.sapling_proof_keys().len(), input_scopes.len());
            for ((piece, projection), expected_count) in projections.into_iter().zip([32, 64, 128])
            {
                assert_eq!(
                    projection.canonical_bytes(),
                    completed.canonical_response().len()
                );
                let encoder =
                    vault_protocol::UrFragmentEncoder::for_signing_round_response(response, piece)
                        .unwrap();
                assert_eq!(projection.fragment_count(), encoder.fragment_count());
                assert!(encoder.fragment_count() <= expected_count);
            }
            let verify = |bytes: &[u8]| {
                prepare_request(
                    &account,
                    SpendPolicy::provisional(network),
                    request.clone(),
                    limits,
                )
                .unwrap()
                .verify_response(bytes)
            };
            let verified = verify(completed.canonical_response()).unwrap();
            assert_eq!(verified.response(), response);
            let make_changed = |keys| {
                SigningRoundResponse::new_with_sapling_proof_keys(
                    &request,
                    response.aggregate_review_hash(),
                    response
                        .children()
                        .iter()
                        .map(|child| SigningRoundResponseItem::new(child.signatures().to_vec()))
                        .collect(),
                    keys,
                )
                .unwrap()
            };
            // Mutations below copy only these published public-fixture key
            // values. Production response owners remain non-Clone/zeroizing.
            for offset in [0, 32] {
                let changed_keys = response
                    .sapling_proof_keys()
                    .iter()
                    .map(|key| {
                        let mut bytes = *key.key_bytes();
                        bytes[offset] ^= 1;
                        ScopedSaplingProofKey::from_bytes(key.scope(), bytes.as_slice()).unwrap()
                    })
                    .collect();
                let changed = make_changed(changed_keys).encode_sensitive().unwrap();
                assert!(verify(&changed).is_err());
            }
            let noncanonical = response
                .sapling_proof_keys()
                .iter()
                .map(|key| {
                    let mut bytes = *key.key_bytes();
                    bytes[32..].fill(0xff);
                    ScopedSaplingProofKey::from_bytes(key.scope(), bytes.as_slice()).unwrap()
                })
                .collect();
            assert!(verify(&make_changed(noncanonical).encode_sensitive().unwrap()).is_err());
            if input_scopes.len() == 2 {
                let key = &response.sapling_proof_keys()[0];
                let missing = make_changed(vec![
                    ScopedSaplingProofKey::from_bytes(key.scope(), key.key_bytes()).unwrap(),
                ]);
                assert!(verify(&missing.encode_sensitive().unwrap()).is_err());
                let swapped = response
                    .sapling_proof_keys()
                    .iter()
                    .enumerate()
                    .map(|(index, key)| {
                        let mut bytes = *key.key_bytes();
                        bytes[32..].copy_from_slice(
                            &response.sapling_proof_keys()[1 - index].key_bytes()[32..],
                        );
                        ScopedSaplingProofKey::from_bytes(key.scope(), bytes.as_slice()).unwrap()
                    })
                    .collect();
                assert!(verify(&make_changed(swapped).encode_sensitive().unwrap()).is_err());
            } else {
                // Both keys genuinely match this public account, but one is
                // unused by the retained request and therefore still invalid.
                let params = if network == NetworkId::Mainnet {
                    Network::MainNetwork
                } else {
                    Network::TestNetwork
                };
                let sk = zcash_keys::keys::sapling::spending_key(
                    &SYNTHETIC_VAULT_SEED,
                    params.network_type().coin_type(),
                    zip32::AccountId::ZERO,
                );
                let internal = sk.derive_internal();
                let extra = [
                    (SaplingProofKeyScope::External, &sk.expsk),
                    (SaplingProofKeyScope::Internal, &internal.expsk),
                ]
                .into_iter()
                .map(|(scope, key)| {
                    let pgk = key.proof_generation_key();
                    ScopedSaplingProofKey::from_parts(
                        scope,
                        &pgk.ak.to_bytes(),
                        &pgk.nsk.to_bytes(),
                    )
                    .unwrap()
                })
                .collect();
                assert!(verify(&make_changed(extra).encode_sensitive().unwrap()).is_err());
            }
        }
    }
}

#[test]
fn supplied_sapling_anchor_must_match_the_complete_note_witness() {
    let original = build(NetworkId::Testnet, Scope::External, true);
    let anchor = original.sapling().anchor().unwrap();
    let compact = Pczt::parse(&signer_view_bytes(&original.serialize().unwrap()).unwrap()).unwrap();
    assert!(compact.sapling().anchor().is_none());
    let matching = altered(compact.clone(), |json| {
        json["sapling"]["anchor"] = json!(anchor)
    });
    validate_public_bytes(matching.serialize().unwrap()).unwrap();
    let changed = altered(compact, |json| {
        json["sapling"]["anchor"] = json!(sapling::Anchor::empty_tree().to_bytes())
    });
    assert_eq!(
        validate_public_bytes(changed.serialize().unwrap())
            .err()
            .unwrap(),
        SpendError::InvalidCommitment("Sapling witness anchor mismatch".to_owned())
    );
}
