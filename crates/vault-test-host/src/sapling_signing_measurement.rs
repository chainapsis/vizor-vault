//! Public synthetic Sapling producer, original-PCZT application and host timing.
//! This module is confined to the online, proving-enabled fixture host.

use std::{path::Path, time::Instant};

use anyhow::{Context, Result, anyhow, ensure};
use incrementalmerkletree::Retention;
use orchard::keys::{FullViewingKey, Scope, SpendingKey};
use pasta_curves::group::ff::PrimeField;
use pczt::{
    Pczt,
    roles::{
        creator::Creator, io_finalizer::IoFinalizer, prover::Prover, redactor::Redactor,
        signer::Signer, spend_finalizer::SpendFinalizer, tx_extractor::TransactionExtractor,
        updater::Updater,
    },
};
use rand::{SeedableRng, rngs::StdRng};
use sapling::{Node, Note, Rseed, value::NoteValue};
use secrecy::zeroize::Zeroizing;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use shardtree::{ShardTree, store::memory::MemoryShardStore};
use vault_core::{
    signing_account::SigningAccountContext, signing_round_verification::SigningRoundLimits,
    signing_round_verification::prepare_request, spend::SpendPolicy,
};
use vault_protocol::{
    NetworkId, PoolId, RequestId, SaplingProofKeyScope, SigningRequest,
    logical_manifest::LogicalOperationId,
    signing_limits::{ORDINARY_RESPONSE, RESPONSE_FRAGMENT_BYTES},
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};
use vault_store::native_vault::VaultDraft;
use zcash_client_backend::fees::StandardFeeRule;
use zcash_primitives::transaction::{
    TxVersion,
    builder::{BuildConfig, Builder, BundlePadding},
};
use zcash_protocol::{
    consensus::{Network, NetworkConstants, Parameters},
    memo::MemoBytes,
    value::Zatoshis,
};

use crate::fixture::{
    SYNTHETIC_VAULT_SEED, effect_hash, signer_view_bytes, synthetic_nu6_3_target_height,
};

use crate::retained_response_facts;

#[derive(Clone, Copy, Debug)]
pub enum Destination {
    Sapling,
    Orchard,
    Ironwood,
    MigrationIronwood,
    ExternalIronwood,
    Transparent,
    OwnedTransparent,
    TransparentScriptHash,
}

/// How the producer fills the Sapling two-output and Orchard-family
/// two-action minimums.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Padding {
    /// Explicit zero-value outputs to the account's own addresses.
    Owned,
    /// Only the real outputs; the builder adds its random-address dummies,
    /// as Vizor Wallet's builder does.
    Upstream,
}

pub const APP_CASES: &[(&str, &str)] = &[
    ("base-owned-sapling-ironwood", "ironwood"),
    ("base-external-sapling-ironwood", "external-ironwood"),
];

/// Packages each current public Sapling cycle alongside the frozen corpus.
pub fn package_app_case(output: &Path, case: &str, destination: &str) -> Result<Vec<Value>> {
    let request = public_case_request(destination)?;
    let bytes = request.encode()?;
    let original = load_public_fixture(destination, "original.pczt")?;
    let policy = public_fixture_policy(&original)?;
    let mut words = [0; 24];
    words[23] = 102;
    let export = VaultDraft::restore_for_network(&words, NetworkId::Testnet)
        .map_err(debug_error)?
        .complete_restore()
        .map_err(debug_error)?
        .account_export()
        .map_err(debug_error)?;
    let account = SigningAccountContext::from_account_export(&export)?;
    let prepared = prepare_request(&account, policy, request.clone(), product_limits())
        .map_err(debug_error)?;
    let review = prepared.review();
    let response =
        public_case_response(destination, &request, review.binding())?.encode_sensitive()?;
    let verified = verify_public_case_response(destination, &response)?;
    ensure!(
        verified.signature_count == 2 && verified.child_count == 1,
        "public Sapling signature inventory"
    );
    let member = prepared
        .member_reviews()
        .next()
        .unwrap()
        .1
        .payment()
        .context("payment review")?;
    let member_hash = prepared.member_review_hashes().next().unwrap().1;
    let signer = request.children()[0].request().pczt();
    let audit = json!({"ordinal":0,"originalBytes":original.len(),"originalSha256":hex::encode(Sha256::digest(&original)),
        "signerBytes":signer.len(),"signerSha256":hex::encode(Sha256::digest(signer)),
        "effectHash":hex::encode(member.effect_hash),"shieldedSighash":hex::encode(member.shielded_sighash),
        "requiredSignatures":member.required_signatures.iter().map(|s|json!({"pool":format!("{:?}",s.pool).to_lowercase(),"actionIndex":s.action_index})).collect::<Vec<_>>()});
    let review_json = json!({"requestDigest":hex::encode(request.round_digest().as_bytes()),
        "aggregateReviewBinding":hex::encode(review.binding().as_bytes()),
        "feeZat":review.fee_zat(),"totalLeavingZat":review.total_leaving_zat(),
        "pools":review.pools().iter().map(|p|json!({"pool":format!("{:?}",p.pool()).to_lowercase(),"inputZat":p.input_zat(),"ownedOutputZat":p.owned_output_zat(),"externalOutputZat":p.external_output_zat(),"netZat":p.net_zat().to_string()})).collect::<Vec<_>>(),
        "verifiedIntermediates":[],"memberReviewHashes":[{"ordinal":0,"reviewHash":hex::encode(member_hash.as_bytes())}],"members":[audit.clone()]});
    let case_json = json!({"schema":"vizor-signing-round-verification-case-v1","case":case,"network":"testnet",
        "identityProfile":"base","producer":"sapling_signing_measurement::build_public",
        "memberCount":1,"roundCount":1,"operationId":hex::encode(request.operation_id().as_bytes()),
        "accountCommitment":hex::encode(export.account_commitment.as_bytes()),
        "rounds":[{"requestIndex":0,"operationId":hex::encode(request.operation_id().as_bytes()),"requestDigest":hex::encode(request.round_digest().as_bytes())}],
        "members":[audit],"edges":[],"limits":limit_metadata(),
        "typedTransparentApplication":"not_applicable","originalAndSignerLabelsPreserved":true});
    let projected = prepared
        .response_projection(RESPONSE_FRAGMENT_BYTES)
        .map_err(debug_error)?;
    let decoded = vault_protocol::signing_round::SigningRoundResponse::decode(&response)?;
    let actual = vault_protocol::UrFragmentEncoder::for_signing_round_response(
        &decoded,
        RESPONSE_FRAGMENT_BYTES,
    )?
    .fragment_count();
    ensure!(
        projected.canonical_bytes() == response.len() && projected.fragment_count() == actual,
        "Sapling response projection"
    );
    let projection = json!({
        "fragmentDataBytes": RESPONSE_FRAGMENT_BYTES,
        "projectedCanonicalBytes": projected.canonical_bytes(),
        "projectedPrimaryFragmentCount": projected.fragment_count(),
        "actualCanonicalBytes": response.len(),
        "actualPrimaryFragmentCount": actual,
        "maximumPrimaryFragments": ORDINARY_RESPONSE.frames,
    });
    let mut encoder = vault_protocol::UrFragmentEncoder::for_signing_round_request(&request, 200)?;
    let frames = (0..encoder.fragment_count())
        .map(|_| encoder.next_fragment())
        .collect::<std::result::Result<Vec<_>, _>>()?;
    // A single local-ordinal member has 152 bytes of independent framing.
    ensure!(bytes.len() == signer.len() + 152, "Sapling request framing");
    let expected_frames = bytes.len().div_ceil(200);
    ensure!(
        frames.len() == expected_frames,
        "public Sapling request frame count"
    );
    let mut replay = vault_protocol::signing_round::SigningRoundRequestReassembler::new();
    let mut completed = None;
    for (i, frame) in frames.iter().enumerate() {
        match replay.receive(frame, std::time::Duration::from_millis(i as u64))? {
            vault_protocol::signing_round::SigningRoundRequestReceiveStatus::Complete(v) => {
                completed = Some(*v)
            }
            vault_protocol::signing_round::SigningRoundRequestReceiveStatus::Pending { .. } => {}
            _ => anyhow::bail!("non-unique public request frames"),
        }
    }
    ensure!(
        completed == Some(request.clone()),
        "public request frame replay"
    );
    let frames_json = json!({"schema":"vault.signing-round-app-e2e-frames.v1","message":"SigningRoundRequest",
        "urType":vault_protocol::UrMessageType::RoundRequest.as_str(),"fragmentDataBytes":200,"frames":frames});
    let root = output.join(case);
    std::fs::create_dir(&root)?;
    std::fs::create_dir(root.join("rounds"))?;
    let account_bytes = vault_protocol::Message::AccountExport(export).encode()?;
    let case_bytes = serde_json::to_vec_pretty(&case_json)?;
    let review_bytes = serde_json::to_vec_pretty(&review_json)?;
    let projection_bytes = serde_json::to_vec_pretty(&projection)?;
    let frames_bytes = serde_json::to_vec_pretty(&frames_json)?;
    // Borrow the zeroizing response directly through publication; do not make
    // an ordinary Vec copy containing the scoped public proof keys.
    let entries = [
        ("account-export.cbor", account_bytes.as_slice()),
        ("case.json", case_bytes.as_slice()),
        ("rounds/000-request.cbor", bytes.as_slice()),
        ("rounds/000-response.cbor", response.as_slice()),
        ("rounds/000-review.json", review_bytes.as_slice()),
        ("rounds/000-projection.json", projection_bytes.as_slice()),
        ("rounds/000-request-frames.json", frames_bytes.as_slice()),
    ];
    entries.into_iter().map(|(name,data)| {
        std::fs::write(root.join(name),data)?;
        Ok(json!({"path":format!("{case}/{name}"),"bytes":data.len(),"sha256":hex::encode(Sha256::digest(data))}))
    }).collect()
}

/// Real builder output with explicit owned padding and both input scopes.
pub fn build_public(network: NetworkId, spends: usize, destination: Destination) -> Result<Pczt> {
    build_notes(network, spends, destination, None)
}

/// Real builder output with the builder's own random-address padding.
pub fn build_public_upstream(
    network: NetworkId,
    spends: usize,
    destination: Destination,
    branch: vault_core::SupportedConsensusBranch,
) -> Result<Pczt> {
    build_with_padding(
        network,
        spends,
        destination,
        None,
        None,
        BuildOptions {
            target: target_for_branch(network, branch)?,
            version: None,
            padding: Padding::Upstream,
        },
    )
}

struct BuildOptions {
    target: u32,
    version: Option<TxVersion>,
    padding: Padding,
}

fn target_for_branch(
    network: NetworkId,
    branch: vault_core::SupportedConsensusBranch,
) -> Result<u32> {
    match branch {
        vault_core::SupportedConsensusBranch::Nu6_3 => synthetic_nu6_3_target_height(network),
        vault_core::SupportedConsensusBranch::Nu7 => {
            crate::fixture::synthetic_nu7_target_height(network)
        }
        vault_core::SupportedConsensusBranch::Nu8 => {
            crate::fixture::synthetic_nu8_target_height(network)
        }
    }
}

fn build_notes(
    network: NetworkId,
    spends: usize,
    destination: Destination,
    provided: Option<Vec<(sapling::keys::FullViewingKey, Note)>>,
) -> Result<Pczt> {
    build_notes_at_height(
        network,
        spends,
        destination,
        provided,
        synthetic_nu6_3_target_height(network)?,
    )
}

fn build_notes_at_height(
    network: NetworkId,
    spends: usize,
    destination: Destination,
    provided: Option<Vec<(sapling::keys::FullViewingKey, Note)>>,
    target: u32,
) -> Result<Pczt> {
    build_notes_with_version(network, spends, destination, provided, target, None)
}

fn build_notes_with_version(
    network: NetworkId,
    spends: usize,
    destination: Destination,
    provided: Option<Vec<(sapling::keys::FullViewingKey, Note)>>,
    target: u32,
    version: Option<TxVersion>,
) -> Result<Pczt> {
    build_with_paths(
        network,
        spends,
        destination,
        provided,
        target,
        version,
        None,
    )
}

fn build_with_paths(
    network: NetworkId,
    spends: usize,
    destination: Destination,
    provided: Option<Vec<(sapling::keys::FullViewingKey, Note)>>,
    target: u32,
    version: Option<TxVersion>,
    restored: Option<Vec<sapling::MerklePath>>,
) -> Result<Pczt> {
    build_with_padding(
        network,
        spends,
        destination,
        provided,
        restored,
        BuildOptions {
            target,
            version,
            padding: Padding::Owned,
        },
    )
}

fn build_with_padding(
    network: NetworkId,
    spends: usize,
    destination: Destination,
    provided: Option<Vec<(sapling::keys::FullViewingKey, Note)>>,
    restored: Option<Vec<sapling::MerklePath>>,
    options: BuildOptions,
) -> Result<Pczt> {
    let BuildOptions {
        target,
        version,
        padding,
    } = options;
    let owned_padding = padding == Padding::Owned;
    ensure!((1..=64).contains(&spends), "public spend count is 1..64");
    let chained = provided.is_some();
    let params = crate::fixture::synthetic_schedule(network);
    let dfvk = zcash_keys::keys::sapling::spending_key(
        &SYNTHETIC_VAULT_SEED,
        params.network_type().coin_type(),
        zip32::AccountId::ZERO,
    )
    .to_diversifiable_full_viewing_key();
    let orchard = FullViewingKey::from(
        &SpendingKey::from_zip32_seed(
            &SYNTHETIC_VAULT_SEED,
            params.network_type().coin_type(),
            zip32::AccountId::ZERO,
        )
        .unwrap(),
    );
    let mut tree = ShardTree::<_, 32, 16>::new(MemoryShardStore::<Node, u32>::empty(), 100);
    let notes: Vec<_> = provided.unwrap_or_else(|| {
        (0..spends)
            .map(|i| {
                let internal = i % 2 == 1;
                let fvk = if internal {
                    dfvk.to_internal_fvk()
                } else {
                    dfvk.fvk().clone()
                };
                let address = if internal {
                    dfvk.change_address().1
                } else {
                    dfvk.default_address().1
                };
                let mut seed = [0x52; 32];
                seed[..8].copy_from_slice(&(i as u64).to_le_bytes());
                let note = Note::from_parts(
                    address,
                    NoteValue::from_raw(1_000_000),
                    Rseed::AfterZip212(seed),
                );
                (fvk, note)
            })
            .collect()
    });
    let input_total: u64 = notes.iter().map(|(_, note)| note.value().inner()).sum();
    ensure!(notes.len() == spends, "unexpected public input count");
    let paths = if let Some(paths) = restored {
        ensure!(paths.len() == spends, "missing restored witness");
        paths
    } else {
        for (_, note) in &notes {
            tree.append(Node::from_cmu(&note.cmu()), Retention::Marked)
                .unwrap();
        }
        tree.checkpoint(target - 1).unwrap();
        (0..spends)
            .map(|i| {
                tree.witness_at_checkpoint_depth((i as u64).into(), 0)
                    .unwrap()
                    .unwrap()
            })
            .collect()
    };
    let root = paths[0].root(Node::from_cmu(&notes[0].1.cmu()));
    for ((_, note), path) in notes.iter().zip(&paths) {
        ensure!(
            path.root(Node::from_cmu(&note.cmu())) == root,
            "inconsistent witness root"
        );
    }
    let anchor = root.into();
    let has_orchard = matches!(destination, Destination::Orchard);
    let has_ironwood = matches!(
        destination,
        Destination::Ironwood | Destination::MigrationIronwood | Destination::ExternalIronwood
    );
    let migration = matches!(destination, Destination::MigrationIronwood);
    let receiving_actions = if migration {
        1
    } else if has_orchard || has_ironwood {
        2
    } else {
        0
    };
    let has_transparent = matches!(
        destination,
        Destination::Transparent
            | Destination::OwnedTransparent
            | Destination::TransparentScriptHash
    );
    let foreign = FullViewingKey::from(
        &SpendingKey::from_zip32_seed(
            &[0x8a; 64],
            params.network_type().coin_type(),
            zip32::AccountId::ZERO,
        )
        .unwrap(),
    )
    .address_at(0u32, Scope::External);
    let owned_transparent_pubkey = transparent::keys::AccountPrivKey::from_seed(
        &params,
        &SYNTHETIC_VAULT_SEED,
        zip32::AccountId::ZERO,
    )
    .map_err(debug_error)?
    .to_account_pubkey()
    .derive_address_pubkey(
        transparent::keys::TransparentKeyScope::EXTERNAL,
        transparent::keys::NonHardenedChildIndex::from_index(0).unwrap(),
    )
    .map_err(debug_error)?;
    let transparent_address = if matches!(destination, Destination::OwnedTransparent) {
        transparent::address::TransparentAddress::from_pubkey(&owned_transparent_pubkey)
    } else if matches!(destination, Destination::TransparentScriptHash) {
        transparent::address::TransparentAddress::ScriptHash([0x8c; 20])
    } else {
        transparent::address::TransparentAddress::PublicKeyHash([0x8b; 20])
    };
    let mut builder = Builder::new(
        params,
        target.into(),
        BuildConfig::Standard {
            sapling_anchor: Some(anchor),
            orchard_anchor: has_orchard.then(orchard::Anchor::empty_tree),
            ironwood_anchor: has_ironwood.then(orchard::Anchor::empty_tree),
            orchard_padding: BundlePadding::DEFAULT,
            ironwood_padding: if migration {
                BundlePadding::UNPADDED
            } else {
                BundlePadding::DEFAULT
            },
        },
    );
    for ((fvk, note), path) in notes.into_iter().zip(paths) {
        builder
            .add_sapling_spend::<StandardFeeRule>(fvk, note, path)
            .map_err(|e| anyhow!("public Sapling input: {e:?}"))?;
    }
    // ZIP317 counts max(S spends, S outputs), plus the actual receiving actions.
    let actions = spends.max(2) + receiving_actions + usize::from(has_transparent);
    let fee = 5_000 * actions.max(2) as u64;
    let remaining = input_total - fee;
    for (i, address) in [dfvk.default_address().1, dfvk.change_address().1]
        .into_iter()
        .enumerate()
    {
        let value = if matches!(destination, Destination::Sapling) && i == 0 {
            remaining
        } else {
            0
        };
        // Upstream producers add only real outputs; the builder pads the rest.
        if !owned_padding && value == 0 {
            continue;
        }
        builder
            .add_sapling_output::<StandardFeeRule>(
                None,
                address,
                Zatoshis::from_u64(value).unwrap(),
                MemoBytes::empty(),
            )
            .map_err(|e| anyhow!("public owned Sapling output: {e:?}"))?;
    }
    // The padded bundle still has `receiving_actions` actions for the fee.
    let receiving_outputs = if owned_padding {
        receiving_actions
    } else {
        receiving_actions.min(1)
    };
    for i in 0..receiving_outputs {
        let address = if i == 0 && matches!(destination, Destination::ExternalIronwood) {
            foreign
        } else {
            orchard.address_at(i as u32, Scope::Internal)
        };
        let value = Zatoshis::from_u64(if i == 0 { remaining } else { 0 }).unwrap();
        if has_orchard {
            builder
                .add_orchard_change_output::<StandardFeeRule>(
                    orchard.clone(),
                    None,
                    address,
                    value,
                    MemoBytes::empty(),
                )
                .map_err(|e| anyhow!("public owned Orchard output: {e:?}"))?;
        } else {
            builder
                .add_ironwood_output::<StandardFeeRule>(None, address, value, MemoBytes::empty())
                .map_err(|e| anyhow!("public owned Ironwood output: {e:?}"))?;
        }
    }
    if has_transparent {
        builder
            .add_transparent_output(&transparent_address, Zatoshis::from_u64(remaining).unwrap())
            .map_err(|e| anyhow!("public transparent output: {e:?}"))?;
    }
    if let Some(version) = version {
        builder
            .propose_version::<std::convert::Infallible>(version)
            .map_err(debug_error)?;
    }
    let built = builder
        .build_for_pczt(
            StdRng::from_seed([if chained { 0x76 } else { 0x73 }; 32]),
            &StandardFeeRule::Zip317,
        )
        .map_err(|e| anyhow!("public builder: {e:?}"))?;
    let created = Creator::build_from_parts(built.pczt_parts).context("creator")?;
    let external_indices: Vec<_> = created
        .ironwood()
        .actions()
        .iter()
        .enumerate()
        .filter_map(|(i, a)| {
            (a.output().recipient() == &Some(foreign.to_raw_address_bytes())).then_some(i)
        })
        .collect();
    let address =
        zcash_keys::address::UnifiedAddress::from_receivers(Some(foreign), None, None, None, None)
            .unwrap()
            .encode(&params);
    let mut owned_transparent_derivation = if matches!(destination, Destination::OwnedTransparent) {
        let fingerprint =
            zip32::fingerprint::SeedFingerprint::from_seed(&SYNTHETIC_VAULT_SEED).unwrap();
        Some(
            transparent::pczt::Bip32Derivation::parse(
                fingerprint.to_bytes(),
                vec![
                    44 | 1 << 31,
                    params.network_type().coin_type() | 1 << 31,
                    1 << 31,
                    0,
                    0,
                ],
            )
            .map_err(debug_error)?,
        )
    } else {
        None
    };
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
        .map_err(debug_error)?
        .update_transparent_with(|mut bundle| {
            if has_transparent {
                bundle.update_output_with(0, |mut output| {
                    if let Some(derivation) = owned_transparent_derivation.take() {
                        output
                            .set_bip32_derivation(owned_transparent_pubkey.serialize(), derivation);
                    }
                    output.set_user_address(
                        zcash_keys::address::Address::Transparent(transparent_address)
                            .encode(&params),
                    );
                    Ok(())
                })?;
            }
            Ok(())
        })
        .map_err(debug_error)?
        .finish();
    IoFinalizer::new(updated)
        .finalize_io()
        .map_err(|e| anyhow!("I/O finalizer: {e:?}"))
}

/// Measures admitted cases and records bounded refusals without treating them
/// as signing samples. When params is Some, completes real proof/extraction.
pub fn measure(
    network: NetworkId,
    spends: usize,
    destination: Destination,
    params: Option<&Path>,
) -> Result<Value> {
    measure_capture(network, spends, destination, params, None)
}

/// Captures only the hard-coded public synthetic producer, in a fresh directory.
pub fn measure_capture(
    network: NetworkId,
    spends: usize,
    destination: Destination,
    params: Option<&Path>,
    capture: Option<&Path>,
) -> Result<Value> {
    measure_capture_for_branch(
        network,
        spends,
        destination,
        vault_core::SupportedConsensusBranch::Nu6_3,
        None,
        params,
        capture,
    )
}

/// Runs the same public producer and signer/prover pipeline at an exact admitted era.
pub fn measure_capture_for_branch(
    network: NetworkId,
    spends: usize,
    destination: Destination,
    branch: vault_core::SupportedConsensusBranch,
    version: Option<TxVersion>,
    params: Option<&Path>,
    capture: Option<&Path>,
) -> Result<Value> {
    let target = target_for_branch(network, branch)?;
    let original = build_notes_with_version(network, spends, destination, None, target, version)?;
    measure_original(network, spends, destination, original, params, capture)
}

/// Runs the same pipeline on the builder's own random-address padding.
pub fn measure_capture_upstream(
    network: NetworkId,
    spends: usize,
    destination: Destination,
    branch: vault_core::SupportedConsensusBranch,
    params: Option<&Path>,
    capture: Option<&Path>,
) -> Result<Value> {
    let original = build_public_upstream(network, spends, destination, branch)?;
    measure_original(network, spends, destination, original, params, capture)
}

/// Public upstream-padding cases retained under fixtures/sapling-upstream-padding.
/// Each is a Testnet NU7 build with two Sapling inputs, one per scope.
pub const UPSTREAM_CASES: &[(&str, Destination)] = &[
    ("external-ironwood", Destination::ExternalIronwood),
    ("transparent", Destination::Transparent),
    ("owned-transparent", Destination::OwnedTransparent),
    ("ironwood", Destination::Ironwood),
];

/// The deterministic original PCZT and its one-member round for a case.
pub fn upstream_case(destination: Destination) -> Result<(Vec<u8>, SigningRoundRequest)> {
    let network = NetworkId::Testnet;
    let original = build_public_upstream(
        network,
        2,
        destination,
        vault_core::SupportedConsensusBranch::Nu7,
    )?
    .serialize()
    .map_err(debug_error)?;
    let mut words = [0; 24];
    words[23] = 102;
    let export = VaultDraft::restore_for_network(&words, network)
        .map_err(debug_error)?
        .complete_restore()
        .map_err(debug_error)?
        .account_export()
        .map_err(debug_error)?;
    let child = SigningRequest::new(
        RequestId::new([0x74; 32]),
        network,
        export.account_commitment,
        signer_view_bytes(&original)?,
    )?;
    let request = SigningRoundRequest::new(
        LogicalOperationId::new([0x75; 32]),
        network,
        export.account_commitment,
        vec![SigningRoundRequestChild::new(0, child)],
    )?;
    Ok((original, request))
}

fn measure_original(
    network: NetworkId,
    spends: usize,
    destination: Destination,
    original: Pczt,
    params: Option<&Path>,
    capture: Option<&Path>,
) -> Result<Value> {
    measure_with_views(
        network,
        spends,
        destination,
        original,
        params,
        capture,
        None,
    )
}

fn measure_with_views(
    network: NetworkId,
    spends: usize,
    destination: Destination,
    original: Pczt,
    params: Option<&Path>,
    capture: Option<&Path>,
    views: Option<&[sapling::keys::FullViewingKey; 2]>,
) -> Result<Value> {
    let branch =
        vault_core::SupportedConsensusBranch::try_from(*original.global().consensus_branch_id())
            .map_err(debug_error)?;
    let policy = SpendPolicy::provisional_exact(network, branch);
    let original_bytes = original
        .clone()
        .serialize()
        .map_err(|e| anyhow!("serialize original: {e:?}"))?;
    let signer = signer_view_bytes(&original_bytes)?;
    if let Some(root) = capture {
        ensure!(!root.exists(), "public capture directory must be fresh");
        std::fs::create_dir_all(root)?;
        std::fs::write(root.join("original.pczt"), &original_bytes)?;
        std::fs::write(root.join("signer.pczt"), &signer)?;
    }
    let mut words = [0; 24];
    words[23] = 102;
    let material = VaultDraft::restore_for_network(&words, network)
        .map_err(debug_error)?
        .complete_restore()
        .map_err(debug_error)?;
    let export = material.account_export().map_err(debug_error)?;
    let identity = material.process_viewing_identity().map_err(debug_error)?;
    let account = SigningAccountContext::from_account_export(&export)?;
    let base = json!({"limitProfile":"mobile-unified","limits":limit_metadata(),"network":format!("{network:?}"),"destination":format!("{destination:?}"),
        "spends":spends,"transactionVersion":original.global().tx_version(),"consensusBranchId":original.global().consensus_branch_id(),"saplingOutputs":original.sapling().outputs().len(),
        "orchardActions":original.orchard().actions().len(),"ironwoodActions":original.ironwood().actions().len(),
        "originalBytes":original_bytes.len(),"signerBytes":signer.len()});
    let child = match SigningRequest::new(
        RequestId::new([0x74; 32]),
        network,
        export.account_commitment,
        signer,
    ) {
        Ok(v) => v,
        Err(e) => {
            return Ok(
                json!({"case":base,"admitted":false,"stage":"request","cause":format!("{e:?}")}),
            );
        }
    };
    let request = SigningRoundRequest::new(
        LogicalOperationId::new([0x75; 32]),
        network,
        export.account_commitment,
        vec![SigningRoundRequestChild::new(0, child)],
    )?;
    let limits = product_limits();
    let start = Instant::now();
    let prepared = match identity.prepare_signing_request(policy, request.clone(), limits) {
        Ok(v) => v,
        Err(e) => {
            return Ok(
                json!({"case":base,"admitted":false,"stage":"review","cause":format!("{e:?}"),"reviewMs":start.elapsed().as_secs_f64()*1000.0}),
            );
        }
    };
    let review_ms = start.elapsed().as_secs_f64() * 1000.0;
    let payment = prepared
        .member_reviews()
        .next()
        .unwrap()
        .1
        .payment()
        .unwrap();
    let reviewed_outputs: Vec<_> = payment
        .outputs
        .iter()
        .map(|output| {
            json!({
                "pool": format!("{:?}", output.pool),
                "role": format!("{:?}", output.role),
                "addressKind": format!("{:?}", output.address_kind),
                "receiverKind": format!("{:?}", output.receiver_kind),
                "amountZat": output.amount_zat,
                "memoAbsent": output.memo.is_none(),
            })
        })
        .collect();
    if matches!(
        destination,
        Destination::Transparent
            | Destination::OwnedTransparent
            | Destination::TransparentScriptHash
    ) {
        let output = payment
            .outputs
            .iter()
            .find(|output| output.pool == vault_core::spend::ReviewPool::Transparent)
            .context("public transparent recipient fact")?;
        ensure!(
            output.amount_zat > 0
                && output.address_kind == vault_core::spend::AddressKind::Transparent
                && output.receiver_kind == vault_core::spend::ReceiverKind::Transparent
                && output.memo.is_none(),
            "transparent payment keeps its public-pool/address facts"
        );
        let expected_role = if matches!(destination, Destination::OwnedTransparent) {
            vault_core::spend::OutputRole::OwnedExternalPayment
        } else {
            vault_core::spend::OutputRole::ExternalPayment
        };
        ensure!(
            output.role == expected_role,
            "transparent payment ownership remains independently verified"
        );
    }
    let projection_start = Instant::now();
    let projections: Vec<_> = [RESPONSE_FRAGMENT_BYTES, 200, 100]
        .into_iter()
        .map(|piece| {
            let p = prepared.response_projection(piece).unwrap();
            json!({"piece":piece,"bytes":p.canonical_bytes(),"fragments":p.fragment_count()})
        })
        .collect();
    let projection_ms = projection_start.elapsed().as_secs_f64() * 1000.0;
    let binding = prepared.review().binding();
    let operation = prepared.approve(binding).map_err(debug_error)?;
    let lease = *operation.lease_bytes();
    let sign_start = Instant::now();
    let completed = material
        .finish_signing_round(operation, &lease)
        .map_err(debug_error)?;
    let sign_ms = sign_start.elapsed().as_secs_f64() * 1000.0;
    let verification_start = Instant::now();
    let verified = prepare_request(&account, policy, request, limits)
        .map_err(debug_error)?
        .verify_response(completed.canonical_response())
        .map_err(debug_error)?;
    if let Some(root) = capture {
        std::fs::write(
            root.join("public-response.cbor"),
            completed.canonical_response(),
        )?;
    }
    let response = verified.response();
    let verification_ms = verification_start.elapsed().as_secs_f64() * 1000.0;
    let effects = effect_hash(&original_bytes)?;
    let signed = match views {
        Some(pair) => apply_scoped(pair, original, response)?,
        None => apply_verified_original(network, &export.canonical_ufvk, original, response)?,
    };
    let scopes = response.sapling_proof_keys().len();
    let signature_count = response.children()[0].signatures().len();
    let response_bytes = completed.canonical_response().len();
    drop(verified);
    drop(completed);
    let mut proving_ms = None;
    let mut parameter_ms = None;
    let mut extraction_ms = None;
    let mut tx_bytes = None;
    let checkpoint = if let Some(params) = params {
        let start = Instant::now();
        // The pinned loader independently verifies canonical parameter hashes.
        let sapling_prover = zcash_proofs::load_parameters(
            &params.join("sapling-spend.params"),
            &params.join("sapling-output.params"),
            None,
        );
        let spend_vk = sapling_prover.spend_params.verifying_key();
        let output_vk = sapling_prover.output_params.verifying_key();
        parameter_ms = Some(start.elapsed().as_secs_f64() * 1000.0);
        let proof_start = Instant::now();
        let mut prover = Prover::new(signed)
            .create_sapling_proofs(&sapling_prover.spend_params, &sapling_prover.output_params)
            .map_err(|e| anyhow!("real Sapling proof: {e:?}"))?;
        if prover.requires_orchard_proof() || prover.requires_ironwood_proof() {
            let key = orchard::circuit::ProvingKey::build(
                orchard::circuit::OrchardCircuitVersion::PostNu6_3,
            )
            .unwrap();
            if prover.requires_orchard_proof() {
                prover = prover
                    .create_orchard_proof(&key)
                    .map_err(|e| anyhow!("real Orchard proof: {e:?}"))?;
            }
            if prover.requires_ironwood_proof() {
                prover = prover
                    .create_ironwood_proof(&key)
                    .map_err(|e| anyhow!("real Ironwood proof: {e:?}"))?;
            }
        }
        proving_ms = Some(proof_start.elapsed().as_secs_f64() * 1000.0);
        let proven = prover.finish();
        let sanitized = redact_keys(proven);
        let start = Instant::now();
        let final_pczt = SpendFinalizer::new(sanitized.clone())
            .finalize_spends()
            .map_err(|e| anyhow!("spend finalizer: {e:?}"))?;
        let tx = TransactionExtractor::new(final_pczt)
            .with_sapling(&spend_vk, &output_vk)
            .extract()
            .map_err(|e| anyhow!("proof/signature/binding verification and extraction: {e:?}"))?;
        ensure!(
            *tx.txid().as_ref() == effects,
            "extracted transaction effects changed"
        );
        let mut bytes = Vec::new();
        tx.write(&mut bytes)?;
        tx_bytes = Some(bytes.len());
        extraction_ms = Some(start.elapsed().as_secs_f64() * 1000.0);
        sanitized
    } else {
        redact_keys(signed)
    };
    assert_no_sapling_pgk(&checkpoint)?;
    let checkpoint_bytes = checkpoint.serialize().map_err(debug_error)?;
    assert_no_sapling_pgk(&Pczt::parse(&checkpoint_bytes).map_err(debug_error)?)?;
    if let Some(root) = capture {
        std::fs::write(root.join("sanitized-checkpoint.pczt"), &checkpoint_bytes)?;
    }
    Ok(
        json!({"case":base,"admitted":true,"reviewMs":review_ms,"projectionMs":projection_ms,
        "freshSignAndEncodeMs":sign_ms,"originalVerificationMs":verification_ms,"projections":projections,
        "reviewedOutputs":reviewed_outputs,
        "scopes":scopes,"signatures":signature_count,
        "responseBytes":response_bytes,"proofGenerated":params.is_some(),
        "parameterLoadMs":parameter_ms,"provingMs":proving_ms,"extractionMs":extraction_ms,
        "transactionBytes":tx_bytes,"checkpointSha256":hex::encode(Sha256::digest(&checkpoint_bytes)),"pgkPersisted":false}),
    )
}

/// Checks a returned app response against the pinned current public producer,
/// then applies signatures to its retained full original. No signing is done.
fn load_public_fixture(destination: &str, name: &str) -> Result<Vec<u8>> {
    let fixture_dir = match destination {
        "sapling" | "orchard" | "ironwood" => "sapling-self-only",
        "external-ironwood" | "transparent" | "owned-transparent" | "transparent-script-hash" => {
            "sapling-payments"
        }
        _ => anyhow::bail!("closed public Sapling case"),
    };
    let root = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures")
        .join(fixture_dir);
    let manifest: Value = serde_json::from_slice(&std::fs::read(root.join("manifest.json"))?)?;
    let relative = format!("{destination}/{name}");
    let descriptor = manifest["files"]
        .as_array()
        .context("public fixture inventory")?
        .iter()
        .find(|entry| entry["path"] == relative)
        .context("public fixture descriptor")?;
    let bytes = std::fs::read(root.join(&relative))?;
    ensure!(descriptor["bytes"] == bytes.len(), "public fixture length");
    ensure!(
        descriptor["sha256"] == hex::encode(Sha256::digest(&bytes)),
        "public fixture hash"
    );
    Ok(bytes)
}

fn public_fixture_policy(original: &[u8]) -> Result<SpendPolicy> {
    let pczt = Pczt::parse(original).map_err(debug_error)?;
    let branch =
        vault_core::SupportedConsensusBranch::try_from(*pczt.global().consensus_branch_id())
            .map_err(debug_error)?;
    Ok(SpendPolicy::provisional_exact(NetworkId::Testnet, branch))
}

fn public_case_request(destination: &str) -> Result<SigningRoundRequest> {
    // Frozen public bytes are hash-checked before extracting transaction facts.
    // No former request header is admitted by the product decoder.
    Ok(crate::round_fixture::retained_public_request(
        &load_public_fixture(destination, "round-request.cbor")?,
    ))
}

fn public_case_response(
    destination: &str,
    request: &SigningRoundRequest,
    binding: vault_core::signing_round_verification::SigningRoundReviewBinding,
) -> Result<vault_protocol::signing_round::SigningRoundResponse> {
    let bytes = Zeroizing::new(load_public_fixture(destination, "public-response.cbor")?);
    let facts = retained_response_facts::structural_response(&bytes, request);
    let keys = facts
        .sapling_proof_keys()
        .iter()
        .map(|key| vault_protocol::ScopedSaplingProofKey::from_bytes(key.scope(), key.key_bytes()))
        .collect::<std::result::Result<Vec<_>, _>>()?;
    // Retained signatures authenticate unchanged transaction effects. Only the
    // current verifier supplies approval authority; the old review is discarded.
    Ok(
        vault_protocol::signing_round::SigningRoundResponse::new_with_sapling_proof_keys(
            request,
            vault_protocol::ReviewHash::new(*binding.as_bytes()),
            facts.children().to_vec(),
            keys,
        )?,
    )
}

pub fn verify_public_case_response(
    destination: &str,
    canonical_response: &[u8],
) -> Result<crate::signing_round_verification_fixture::CapturedSigningRoundVerification> {
    let original = load_public_fixture(destination, "original.pczt")?;
    let request = public_case_request(destination)?;
    ensure!(
        request.network() == NetworkId::Testnet && request.children().len() == 1,
        "public fixture round"
    );
    ensure!(
        request.children()[0].request().pczt() == signer_view_bytes(&original)?,
        "original/signer binding"
    );
    let mut words = [0; 24];
    words[23] = 102;
    let material = VaultDraft::restore_for_network(&words, NetworkId::Testnet)
        .map_err(debug_error)?
        .complete_restore()
        .map_err(debug_error)?;
    let export = material.account_export().map_err(debug_error)?;
    let account = SigningAccountContext::from_account_export(&export)?;
    let verified = prepare_request(
        &account,
        public_fixture_policy(&original)?,
        request,
        product_limits(),
    )
    .map_err(debug_error)?
    .verify_response(canonical_response)
    .map_err(debug_error)?;
    let signed = apply_verified_original(
        NetworkId::Testnet,
        &export.canonical_ufvk,
        Pczt::parse(&original).map_err(debug_error)?,
        verified.response(),
    )?;
    let sanitized = redact_keys(signed);
    assert_no_sapling_pgk(&sanitized)?;
    let count = verified.response().children()[0].signatures().len();
    Ok(
        crate::signing_round_verification_fixture::CapturedSigningRoundVerification {
            case: APP_CASES
                .iter()
                .find(|(_, target)| *target == destination)
                .map_or_else(
                    || format!("base-sapling-{destination}"),
                    |(case, _)| (*case).to_owned(),
                ),
            round_index: 0,
            response_sha256: hex::encode(Sha256::digest(canonical_response)),
            child_count: 1,
            signature_count: count,
        },
    )
}

fn apply_verified_original(
    network: NetworkId,
    ufvk: &str,
    original: Pczt,
    response: &vault_protocol::signing_round::SigningRoundResponse,
) -> Result<Pczt> {
    let params_network = if network == NetworkId::Mainnet {
        Network::MainNetwork
    } else {
        Network::TestNetwork
    };
    let ufvk = zcash_keys::keys::UnifiedFullViewingKey::decode(&params_network, ufvk)
        .map_err(debug_error)?;
    let dfvk = ufvk.sapling().context("selected Sapling viewing key")?;
    apply_scoped(
        &[dfvk.fvk().clone(), dfvk.to_internal_fvk()],
        original,
        response,
    )
}

fn apply_scoped(
    views: &[sapling::keys::FullViewingKey; 2],
    original: Pczt,
    response: &vault_protocol::signing_round::SigningRoundResponse,
) -> Result<Pczt> {
    let effects =
        crate::fixture::txid_from_io_finalized_pczt(original.clone()).map_err(debug_error)?;
    let original_sighash = Signer::new(original.clone())
        .map_err(|e| anyhow!("original sighash: {e:?}"))?
        .shielded_sighash();
    // Whole-round verification above precedes all updates to this local copy.
    // All key material here is public fixture data. Production consumer owners
    // require their own zeroization; this host is not Companion integration.
    let working = Updater::new(original)
        .update_sapling_with(|mut bundle| {
            for index in 0..bundle.bundle().spends().len() {
                let spend = &bundle.bundle().spends()[index];
                let external = spend.verify_nullifier(Some(&views[0])).is_ok()
                    && spend.verify_rk(Some(&views[0])).is_ok();
                let internal = spend.verify_nullifier(Some(&views[1])).is_ok()
                    && spend.verify_rk(Some(&views[1])).is_ok();
                assert_ne!(external, internal, "exactly one original spend scope");
                let scope = if external {
                    SaplingProofKeyScope::External
                } else {
                    SaplingProofKeyScope::Internal
                };
                let fvk = if external { &views[0] } else { &views[1] };
                let raw = response
                    .sapling_proof_keys()
                    .iter()
                    .find(|k| k.scope() == scope)
                    .unwrap()
                    .key_bytes();
                let nsk = Option::from(<_ as PrimeField>::from_repr(raw[32..].try_into().unwrap()))
                    .unwrap();
                assert_eq!(&raw[..32], fvk.vk.ak.to_bytes());
                let key = sapling::ProofGenerationKey {
                    ak: fvk.vk.ak.clone(),
                    nsk,
                };
                assert_eq!(key.to_viewing_key().nk, fvk.vk.nk);
                bundle.update_spend_with(index, |mut spend| spend.set_proof_generation_key(key))?;
            }
            Ok(())
        })
        .map_err(|e| anyhow!("attach verified public proving keys: {e:?}"))?
        .finish();
    let mut signing = Signer::new(working).map_err(|e| anyhow!("application: {e:?}"))?;
    for signature in response.children()[0].signatures() {
        let index = signature.action_index as usize;
        match signature.pool {
            PoolId::Sapling => signing.apply_sapling_signature(index, signature.signature.into()),
            PoolId::Orchard => signing.apply_orchard_signature(index, signature.signature.into()),
            PoolId::Ironwood => signing.apply_ironwood_signature(index, signature.signature.into()),
            PoolId::Transparent => return Err(anyhow!("unexpected transparent signature")),
        }
        .map_err(|e| anyhow!("apply original signature: {e:?}"))?;
    }
    ensure!(
        signing.shielded_sighash() == original_sighash,
        "signature application changed sighash"
    );
    let signed = signing.finish();
    ensure!(
        crate::fixture::txid_from_io_finalized_pczt(signed.clone()).map_err(debug_error)?
            == effects,
        "application changed effects"
    );
    Ok(signed)
}

fn limit_metadata() -> serde_json::Value {
    use vault_protocol::signing_limits as limits;
    json!({
        "members": limits::MEMBERS,
        "facts": limits::FACTS,
        "signatures": limits::SIGNATURES,
        "reviewBytes": limits::ACCOUNTED_REVIEW_BYTES,
        "responseItems": limits::MEMBERS,
    })
}

fn product_limits() -> SigningRoundLimits {
    SigningRoundLimits::for_signing_request().unwrap()
}

fn debug_error(error: impl std::fmt::Debug) -> anyhow::Error {
    anyhow!("public-fixture step: {error:?}")
}

fn assert_no_sapling_pgk(pczt: &Pczt) -> Result<()> {
    pczt::roles::verifier::Verifier::new(pczt.clone())
        .with_sapling::<String, _>(|bundle| {
            assert!(
                bundle
                    .spends()
                    .iter()
                    .all(|s| s.proof_generation_key().is_none())
            );
            Ok(())
        })
        .map_err(debug_error)?;
    Ok(())
}

fn redact_keys(pczt: Pczt) -> Pczt {
    Redactor::new(pczt)
        .redact_sapling_with(|mut bundle| {
            bundle.redact_spends(|mut spend| spend.clear_proof_generation_key())
        })
        .finish()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sapling_v5_transparent_payments_sign_against_the_original() {
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            for branch in [
                vault_core::SupportedConsensusBranch::Nu6_3,
                vault_core::SupportedConsensusBranch::Nu7,
                vault_core::SupportedConsensusBranch::Nu8,
            ] {
                let target = match branch {
                    vault_core::SupportedConsensusBranch::Nu6_3 => {
                        synthetic_nu6_3_target_height(network)
                    }
                    vault_core::SupportedConsensusBranch::Nu7 => {
                        crate::fixture::synthetic_nu7_target_height(network)
                    }
                    vault_core::SupportedConsensusBranch::Nu8 => {
                        crate::fixture::synthetic_nu8_target_height(network)
                    }
                }
                .unwrap();
                for destination in [
                    Destination::Transparent,
                    Destination::OwnedTransparent,
                    Destination::TransparentScriptHash,
                ] {
                    let original = build_notes_with_version(
                        network,
                        2,
                        destination,
                        None,
                        target,
                        Some(TxVersion::V5),
                    )
                    .unwrap();
                    assert_eq!(*original.global().tx_version(), 5);
                    let result =
                        measure_original(network, 2, destination, original, None, None).unwrap();
                    assert_eq!(
                        result["admitted"], true,
                        "{network:?}/{branch:?}/{destination:?}: {result}"
                    );
                    assert_eq!(result["signatures"], 2);
                    assert_eq!(result["scopes"], 2);
                    assert_eq!(result["pgkPersisted"], false);
                }
            }
        }
    }

    #[test]
    fn upstream_builder_padding_signs_and_binds_to_the_original_pczt() {
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            for branch in [
                vault_core::SupportedConsensusBranch::Nu6_3,
                vault_core::SupportedConsensusBranch::Nu7,
                vault_core::SupportedConsensusBranch::Nu8,
            ] {
                for destination in [
                    Destination::Sapling,
                    Destination::Ironwood,
                    Destination::ExternalIronwood,
                    Destination::Transparent,
                    Destination::OwnedTransparent,
                    Destination::TransparentScriptHash,
                ] {
                    let original = build_public_upstream(network, 2, destination, branch).unwrap();
                    // The builder, not the producer, supplied the padding.
                    let real_sapling_outputs =
                        usize::from(matches!(destination, Destination::Sapling));
                    assert_eq!(original.sapling().outputs().len(), 2);
                    let result =
                        measure_original(network, 2, destination, original, None, None).unwrap();
                    assert_eq!(
                        result["admitted"], true,
                        "{network:?}/{branch:?}/{destination:?}: {result}"
                    );
                    assert_eq!(result["signatures"], 2);
                    assert_eq!(result["scopes"], 2);
                    assert_eq!(result["pgkPersisted"], false);
                    let listed_sapling = result["reviewedOutputs"]
                        .as_array()
                        .unwrap()
                        .iter()
                        .filter(|output| output["pool"] == "Sapling")
                        .count();
                    assert_eq!(listed_sapling, real_sapling_outputs);
                }
            }
        }
    }

    /// The retained cases are hash-pinned copies of one producer run; dummy
    /// signatures make reruns differ, so the shape is checked, not the bytes.
    /// Set VAULT_SAPLING_UPSTREAM_FIXTURE_OUTPUT to a fresh path to regenerate.
    #[test]
    fn upstream_padding_fixtures_are_retained_builder_padding() {
        let root =
            Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/sapling-upstream-padding");
        if let Some(output) = std::env::var_os("VAULT_SAPLING_UPSTREAM_FIXTURE_OUTPUT") {
            let output = std::path::PathBuf::from(output);
            assert!(!output.exists(), "fixture output must be fresh");
            let mut files = Vec::new();
            for &(case, destination) in UPSTREAM_CASES {
                let (original, request) = upstream_case(destination).unwrap();
                let request = request.encode().unwrap();
                std::fs::create_dir_all(output.join(case)).unwrap();
                for (name, bytes) in [
                    ("original.pczt", &original),
                    ("round-request.cbor", &request),
                ] {
                    let path = format!("{case}/{name}");
                    std::fs::write(output.join(&path), bytes).unwrap();
                    files.push(json!({"path": path, "bytes": bytes.len(),
                        "sha256": hex::encode(Sha256::digest(bytes))}));
                }
            }
            let manifest = json!({"producer": "sapling_signing_measurement::upstream_case",
                "syntheticOnly": true, "network": "testnet", "consensusBranch": "nu7",
                "files": files});
            std::fs::write(
                output.join("manifest.json"),
                serde_json::to_vec_pretty(&manifest).unwrap(),
            )
            .unwrap();
            return;
        }
        let manifest: Value =
            serde_json::from_slice(&std::fs::read(root.join("manifest.json")).unwrap()).unwrap();
        let files = manifest["files"].as_array().unwrap();
        assert_eq!(files.len(), UPSTREAM_CASES.len() * 2);
        for file in files {
            let bytes = std::fs::read(root.join(file["path"].as_str().unwrap())).unwrap();
            assert_eq!(file["bytes"], bytes.len());
            assert_eq!(file["sha256"], hex::encode(Sha256::digest(&bytes)));
        }
        let params = crate::fixture::synthetic_schedule(NetworkId::Testnet);
        let dfvk = zcash_keys::keys::sapling::spending_key(
            &SYNTHETIC_VAULT_SEED,
            params.network_type().coin_type(),
            zip32::AccountId::ZERO,
        )
        .to_diversifiable_full_viewing_key();
        let orchard = FullViewingKey::from(
            &SpendingKey::from_zip32_seed(
                &SYNTHETIC_VAULT_SEED,
                params.network_type().coin_type(),
                zip32::AccountId::ZERO,
            )
            .unwrap(),
        );
        for &(case, destination) in UPSTREAM_CASES {
            let original = std::fs::read(root.join(case).join("original.pczt")).unwrap();
            let request = SigningRoundRequest::decode(
                &std::fs::read(root.join(case).join("round-request.cbor")).unwrap(),
            )
            .unwrap();
            assert_eq!(
                request.children()[0].request().pczt(),
                signer_view_bytes(&original).unwrap()
            );
            let pczt = Pczt::parse(&original).unwrap();
            // Every Sapling output is a zero-value builder dummy to an address
            // the account does not own; the producer added none.
            assert_eq!(pczt.sapling().outputs().len(), 2, "{case}");
            for output in pczt.sapling().outputs() {
                assert_eq!(*output.value(), Some(0), "{case}");
                let recipient =
                    sapling::PaymentAddress::from_bytes(&output.recipient().unwrap()).unwrap();
                let diversifier = *recipient.diversifier();
                assert_ne!(
                    dfvk.diversified_address(diversifier),
                    Some(recipient),
                    "{case}"
                );
                assert_ne!(
                    dfvk.diversified_change_address(diversifier),
                    Some(recipient),
                    "{case}"
                );
            }
            let ironwood_dummies = pczt
                .ironwood()
                .actions()
                .iter()
                .filter(|action| {
                    let recipient = orchard::Address::from_raw_address_bytes(
                        &action.output().recipient().unwrap(),
                    )
                    .unwrap();
                    *action.output().value() == Some(0)
                        && orchard.scope_for_address(&recipient).is_none()
                })
                .count();
            let expected = usize::from(matches!(
                destination,
                Destination::Ironwood | Destination::ExternalIronwood
            ));
            assert_eq!(ironwood_dummies, expected, "{case}");
        }
    }

    #[test]
    fn sapling_external_payments_sign_and_bind_to_the_original_pczt() {
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            for branch in [
                vault_core::SupportedConsensusBranch::Nu6_3,
                vault_core::SupportedConsensusBranch::Nu7,
                vault_core::SupportedConsensusBranch::Nu8,
            ] {
                let target = match branch {
                    vault_core::SupportedConsensusBranch::Nu6_3 => {
                        synthetic_nu6_3_target_height(network)
                    }
                    vault_core::SupportedConsensusBranch::Nu7 => {
                        crate::fixture::synthetic_nu7_target_height(network)
                    }
                    vault_core::SupportedConsensusBranch::Nu8 => {
                        crate::fixture::synthetic_nu8_target_height(network)
                    }
                }
                .unwrap();
                for destination in [
                    Destination::ExternalIronwood,
                    Destination::Transparent,
                    Destination::OwnedTransparent,
                    Destination::TransparentScriptHash,
                ] {
                    let original =
                        build_notes_at_height(network, 2, destination, None, target).unwrap();
                    let result =
                        measure_original(network, 2, destination, original, None, None).unwrap();
                    assert_eq!(
                        result["admitted"], true,
                        "{network:?}/{branch:?}/{destination:?}: {result}"
                    );
                    assert_eq!(result["signatures"], 2);
                    assert_eq!(result["scopes"], 2);
                    assert_eq!(result["pgkPersisted"], false);
                }
            }
        }
    }

    #[test]
    fn nu8_single_action_ironwood_migration_signs_for_either_sapling_scope() {
        let network = NetworkId::Testnet;
        let target = crate::fixture::synthetic_nu8_target_height(network).unwrap();
        let params = crate::fixture::synthetic_schedule(network);
        let dfvk = zcash_keys::keys::sapling::spending_key(
            &SYNTHETIC_VAULT_SEED,
            params.network_type().coin_type(),
            zip32::AccountId::ZERO,
        )
        .to_diversifiable_full_viewing_key();
        for (fvk, address) in [
            (dfvk.fvk().clone(), dfvk.default_address().1),
            (dfvk.to_internal_fvk(), dfvk.change_address().1),
        ] {
            let note = Note::from_parts(
                address,
                NoteValue::from_raw(1_000_000),
                Rseed::AfterZip212([0x52; 32]),
            );
            let destination = Destination::MigrationIronwood;
            let original =
                build_notes_at_height(network, 1, destination, Some(vec![(fvk, note)]), target)
                    .unwrap();
            assert_eq!(*original.global().tx_version(), 6);
            assert_eq!(original.sapling().spends().len(), 1);
            assert_eq!(original.sapling().outputs().len(), 2);
            assert!(
                original
                    .sapling()
                    .outputs()
                    .iter()
                    .all(|output| *output.value() == Some(0))
            );
            assert!(original.transparent().inputs().is_empty());
            assert!(original.transparent().outputs().is_empty());
            assert!(original.orchard().actions().is_empty());
            assert_eq!(original.ironwood().actions().len(), 1);
            pczt::roles::verifier::Verifier::new(original.clone())
                .with_ironwood::<String, _>(|bundle| {
                    let action = &bundle.actions()[0];
                    assert_eq!(action.spend().value().unwrap().inner(), 0);
                    assert!(action.spend().spend_auth_sig().is_some());
                    assert_eq!(action.output().value().unwrap().inner(), 985_000);
                    Ok(())
                })
                .unwrap();
            let proofs = std::env::var_os("VAULT_NU8_SAPLING_PARAMS").map(std::path::PathBuf::from);
            let result =
                measure_original(network, 1, destination, original, proofs.as_deref(), None)
                    .unwrap();
            if proofs.is_some() {
                assert!(result["provingMs"].is_number(), "{result}");
            }
            assert_eq!(result["admitted"], true, "{result}");
            assert_eq!(result["signatures"], 1);
            assert_eq!(result["scopes"], 1);
        }
    }

    #[test]
    fn nu7_and_nu8_sapling_full_signing_proves_extracts_and_exports() {
        use vault_core::SupportedConsensusBranch;

        let Some(params) =
            std::env::var_os("VAULT_NU8_SAPLING_PARAMS").map(std::path::PathBuf::from)
        else {
            eprintln!("NU8-SAPLING skipped: VAULT_NU8_SAPLING_PARAMS is unset");
            return;
        };
        let mut failures = Vec::new();
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            for (prefix, branch, target) in [
                (
                    "nu7",
                    SupportedConsensusBranch::Nu7,
                    crate::fixture::synthetic_nu7_target_height(network).unwrap(),
                ),
                (
                    "nu8",
                    SupportedConsensusBranch::Nu8,
                    crate::fixture::synthetic_nu8_target_height(network).unwrap(),
                ),
            ] {
                for (name, version, pools, original) in [
                    (
                        "sapling-to-transparent-v5",
                        5,
                        [PoolId::Sapling, PoolId::Sapling],
                        build_notes_with_version(
                            network,
                            2,
                            Destination::Transparent,
                            None,
                            target,
                            Some(TxVersion::V5),
                        )
                        .unwrap(),
                    ),
                    (
                        "sapling-to-transparent-v6",
                        6,
                        [PoolId::Sapling, PoolId::Sapling],
                        build_notes_with_version(
                            network,
                            2,
                            Destination::Transparent,
                            None,
                            target,
                            Some(TxVersion::V6),
                        )
                        .unwrap(),
                    ),
                    (
                        "sapling-to-external-ironwood-v6",
                        6,
                        [PoolId::Sapling, PoolId::Sapling],
                        build_notes_at_height(
                            network,
                            2,
                            Destination::ExternalIronwood,
                            None,
                            target,
                        )
                        .unwrap(),
                    ),
                    (
                        "mixed-sapling-ironwood-v6",
                        6,
                        [PoolId::Sapling, PoolId::Ironwood],
                        mixed_original(network, target, 0),
                    ),
                ] {
                    let label = format!("{prefix}/{network:?}/{name}");
                    assert_eq!(*original.global().tx_version(), version, "{label}");
                    assert_eq!(
                        *original.global().consensus_branch_id(),
                        u32::from(branch),
                        "{label}"
                    );
                    let result =
                        crate::nu8_export::sign_prove_extract(network, &original, Some(&params));
                    if branch == SupportedConsensusBranch::Nu8
                        && name == "mixed-sapling-ironwood-v6"
                    {
                        assert_eq!(original.sapling().outputs().len(), 2);
                        assert_eq!(
                            result.err().unwrap().to_string(),
                            "review: UnsupportedSapling",
                            "{label}"
                        );
                        continue;
                    }
                    match result {
                        Ok(signed) => {
                            assert_eq!(signed.signature_pools, pools, "{label}");
                            eprintln!(
                                "NU8-SAPLING {label}: ok v{} pools={:?}",
                                original.global().tx_version(),
                                signed.signature_pools
                            );
                            crate::nu8_export::export_case(
                                &format!("{prefix}-{name}-{network:?}"),
                                network,
                                &original,
                                &signed,
                            )
                            .unwrap();
                        }
                        Err(error) => {
                            eprintln!("NU8-SAPLING {label}: refused {error:#}");
                            failures.push(format!("{label}: {error:#}"));
                        }
                    }
                }
            }
        }
        assert!(failures.is_empty(), "{failures:#?}");
    }

    fn mixed_builder(
        network: NetworkId,
        target: u32,
        svalue: u64,
    ) -> Builder<crate::fixture::SyntheticNu8Schedule, ()> {
        let params = crate::fixture::synthetic_schedule(network);
        let coin = params.network_type().coin_type();
        let s = zcash_keys::keys::sapling::spending_key(
            &SYNTHETIC_VAULT_SEED,
            coin,
            zip32::AccountId::ZERO,
        )
        .to_diversifiable_full_viewing_key();
        let o = FullViewingKey::from(
            &SpendingKey::from_zip32_seed(&SYNTHETIC_VAULT_SEED, coin, zip32::AccountId::ZERO)
                .unwrap(),
        );
        let snote = Note::from_parts(
            s.default_address().1,
            NoteValue::from_raw(1_000_000),
            Rseed::AfterZip212([0x92; 32]),
        );
        let sleaf = Node::from_cmu(&snote.cmu());
        let mut stree = ShardTree::<_, 32, 16>::new(MemoryShardStore::<Node, u32>::empty(), 100);
        stree.append(sleaf, Retention::Marked).unwrap();
        stree.checkpoint(target - 1).unwrap();
        let spath = stree
            .witness_at_checkpoint_depth(0.into(), 0)
            .unwrap()
            .unwrap();
        // Create and decrypt the genuine public V3 note before spending it.
        let version = orchard::bundle::BundleVersion::ironwood_v3();
        let mut funding = orchard::builder::Builder::new(
            orchard::builder::BundleType::DEFAULT,
            version,
            version.default_flags(),
            orchard::Anchor::empty_tree(),
        )
        .unwrap();
        funding
            .add_output(
                None,
                o.address_at(99u32, Scope::External),
                orchard::value::NoteValue::from_raw(1_000_000),
                MemoBytes::empty().into_bytes(),
            )
            .unwrap();
        let (bundle, metadata) = funding
            .build::<i64>(&mut StdRng::from_seed([0x93; 32]))
            .unwrap()
            .unwrap();
        let action = &bundle.actions()[metadata.output_action_index(0).unwrap()];
        let domain = orchard::note_encryption::IronwoodDomain::for_action(action);
        let (inote, _, _) = zcash_note_encryption::try_note_decryption(
            &domain,
            &o.to_ivk(Scope::External).prepare(),
            action,
        )
        .unwrap();
        let cmx: orchard::note::ExtractedNoteCommitment = inote.commitment().into();
        let ileaf = orchard::tree::MerkleHashOrchard::from_cmx(&cmx);
        let mut itree = ShardTree::<_, 32, 16>::new(
            MemoryShardStore::<orchard::tree::MerkleHashOrchard, u32>::empty(),
            100,
        );
        itree.append(ileaf, Retention::Marked).unwrap();
        itree.checkpoint(target - 1).unwrap();
        let ipath = itree
            .witness_at_checkpoint_depth(0.into(), 0)
            .unwrap()
            .unwrap();
        let mut builder = Builder::new(
            params,
            target.into(),
            BuildConfig::Standard {
                sapling_anchor: Some(spath.root(sleaf).into()),
                orchard_anchor: None,
                ironwood_anchor: Some(ipath.root(ileaf).into()),
                orchard_padding: BundlePadding::DEFAULT,
                ironwood_padding: BundlePadding::DEFAULT,
            },
        );
        builder
            .add_sapling_spend::<StandardFeeRule>(s.fvk().clone(), snote, spath)
            .unwrap();
        builder
            .add_ironwood_spend::<StandardFeeRule>(o.clone(), inote, ipath.into())
            .unwrap();
        for (i, address) in [s.default_address().1, s.change_address().1]
            .into_iter()
            .enumerate()
        {
            builder
                .add_sapling_output::<StandardFeeRule>(
                    None,
                    address,
                    Zatoshis::from_u64(if i == 0 { svalue } else { 0 }).unwrap(),
                    MemoBytes::empty(),
                )
                .unwrap();
        }
        for i in 0..2u32 {
            builder
                .add_ironwood_output::<StandardFeeRule>(
                    None,
                    o.address_at(i, Scope::Internal),
                    Zatoshis::from_u64(if i == 0 {
                        2_000_000 - 20_000 - svalue
                    } else {
                        0
                    })
                    .unwrap(),
                    MemoBytes::empty(),
                )
                .unwrap();
        }
        builder
    }

    fn mixed_original(network: NetworkId, target: u32, svalue: u64) -> Pczt {
        use zcash_protocol::consensus::BranchId;
        let build = |height, deposit| {
            mixed_builder(network, height, deposit)
                .build_for_pczt(StdRng::from_seed([0x94; 32]), &StandardFeeRule::Zip317)
        };
        let branch =
            BranchId::for_height(&crate::fixture::synthetic_schedule(network), target.into());
        let parts = if svalue > 1_000_000 && branch == BranchId::Nu8 {
            // ZIP 219 stops the normal producer before Vault sees the request.
            // Also exercise untrusted intake with genuine mixed bundles. Keep
            // the NU8 envelope and fee, replacing both sides of the transfer
            // before IO finalization, while no signatures exist.
            assert!(matches!(
                build(target, svalue),
                Err(zcash_primitives::transaction::builder::Error::SaplingDeposit)
            ));
            let mut envelope = build(target, 0).unwrap().pczt_parts;
            let deposit = build(
                crate::fixture::synthetic_nu7_target_height(network).unwrap(),
                svalue,
            )
            .unwrap()
            .pczt_parts;
            assert_eq!(deposit.consensus_branch_id, BranchId::Nu7);
            assert_eq!(envelope.fee, deposit.fee);
            envelope.sapling = deposit.sapling;
            envelope.ironwood = deposit.ironwood;
            envelope
        } else {
            build(target, svalue).unwrap().pczt_parts
        };
        assert_eq!(parts.consensus_branch_id, branch);
        IoFinalizer::new(Creator::build_from_parts(parts).unwrap())
            .finalize_io()
            .unwrap()
    }

    #[test]
    fn mixed_owned_sapling_ironwood_inputs_sign_in_both_supported_eras_without_new_sapling_funding()
    {
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            for branch in [
                vault_core::SupportedConsensusBranch::Nu6_3,
                vault_core::SupportedConsensusBranch::Nu7,
                vault_core::SupportedConsensusBranch::Nu8,
            ] {
                let target = match branch {
                    vault_core::SupportedConsensusBranch::Nu6_3 => {
                        synthetic_nu6_3_target_height(network)
                    }
                    vault_core::SupportedConsensusBranch::Nu7 => {
                        crate::fixture::synthetic_nu7_target_height(network)
                    }
                    vault_core::SupportedConsensusBranch::Nu8 => {
                        crate::fixture::synthetic_nu8_target_height(network)
                    }
                }
                .unwrap();
                let original = mixed_original(network, target, 0);
                assert_eq!(*original.global().consensus_branch_id(), u32::from(branch));
                let mut words = [0; 24];
                words[23] = 102;
                let export = VaultDraft::restore_for_network(&words, network)
                    .unwrap()
                    .complete_restore()
                    .unwrap()
                    .account_export()
                    .unwrap();
                let validate = |original: Pczt| {
                    let request = SigningRequest::new(
                        RequestId::new([0x99; 32]),
                        network,
                        export.account_commitment,
                        signer_view_bytes(&original.serialize().unwrap()).unwrap(),
                    )
                    .unwrap();
                    vault_core::signing_account::SigningAccountContext::from_account_export(&export)
                        .unwrap()
                        .validate_member(
                            SpendPolicy::provisional_exact(network, branch),
                            &request,
                            vault_core::spend::SpendScope::Single,
                        )
                };
                let deposit = mixed_original(network, target, 1_500_000);
                assert_eq!(*deposit.global().consensus_branch_id(), u32::from(branch));
                assert_eq!(*deposit.sapling().value_sum(), -500_000);
                assert!(matches!(
                    validate(deposit.clone()),
                    Err(vault_core::spend::SpendError::SaplingNewFunds)
                ));
                let refused =
                    measure_original(network, 1, Destination::Ironwood, deposit, None, None)
                        .unwrap();
                assert_eq!(refused["admitted"], false, "{refused}");
                assert_eq!(refused["stage"], "review");
                assert_eq!(refused["cause"], "SaplingNewFunds");

                if branch == vault_core::SupportedConsensusBranch::Nu8 {
                    for (output, mixed) in [
                        (0, original),
                        (500_000, mixed_original(network, target, 500_000)),
                    ] {
                        assert_eq!(mixed.sapling().outputs().len(), 2);
                        assert_eq!(*mixed.sapling().value_sum(), 1_000_000 - output);
                        assert!(matches!(
                            validate(mixed.clone()),
                            Err(vault_core::spend::SpendError::UnsupportedSapling)
                        ));
                        let refused =
                            measure_original(network, 1, Destination::Ironwood, mixed, None, None)
                                .unwrap();
                        assert_eq!(refused["admitted"], false, "{refused}");
                        assert_eq!(refused["stage"], "review");
                        assert_eq!(refused["cause"], "UnsupportedSapling");
                    }
                    continue;
                }
                assert!(
                    validate(original.clone()).is_ok(),
                    "mixed positive validation: {:?}",
                    validate(original.clone()).err()
                );
                let params =
                    std::env::var_os("VAULT_SAPLING_MIXED_PARAMS").map(std::path::PathBuf::from);
                let result = measure_original(
                    network,
                    1,
                    Destination::Ironwood,
                    original,
                    params.as_deref(),
                    None,
                )
                .unwrap();
                if params.is_some() {
                    assert!(result["provingMs"].is_number(), "{result}");
                    println!("{result}");
                }
                assert_eq!(result["admitted"], true, "{result}");
                assert_eq!(result["scopes"], 1);
            }
        }
    }

    #[test]
    fn sapling_orchard_inflow_is_refused_before_approval_in_both_supported_eras() {
        use vault_core::{SupportedConsensusBranch, spend::SpendError};
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            for branch in [
                SupportedConsensusBranch::Nu6_3,
                SupportedConsensusBranch::Nu7,
                SupportedConsensusBranch::Nu8,
            ] {
                let target = match branch {
                    SupportedConsensusBranch::Nu6_3 => synthetic_nu6_3_target_height(network),
                    SupportedConsensusBranch::Nu7 => {
                        crate::fixture::synthetic_nu7_target_height(network)
                    }
                    SupportedConsensusBranch::Nu8 => {
                        crate::fixture::synthetic_nu8_target_height(network)
                    }
                }
                .unwrap();
                let mut words = [0; 24];
                words[23] = 102;
                let material = VaultDraft::restore_for_network(&words, network)
                    .unwrap()
                    .complete_restore()
                    .unwrap();
                let export = material.account_export().unwrap();
                let policy = SpendPolicy::provisional_exact(network, branch);
                for destination in [
                    Destination::Orchard,
                    Destination::Sapling,
                    Destination::Ironwood,
                ] {
                    let original =
                        build_notes_at_height(network, 2, destination, None, target).unwrap();
                    assert_eq!(*original.global().consensus_branch_id(), u32::from(branch));
                    let request = SigningRequest::new(
                        RequestId::new([0x9a; 32]),
                        network,
                        export.account_commitment,
                        signer_view_bytes(&original.clone().serialize().unwrap()).unwrap(),
                    )
                    .unwrap();
                    let result =
                        vault_core::signing_account::SigningAccountContext::from_account_export(
                            &export,
                        )
                        .unwrap()
                        .validate_member(
                            policy,
                            &request,
                            vault_core::spend::SpendScope::Single,
                        );
                    if matches!(destination, Destination::Orchard) {
                        // Genuine commitments, owned padding and signatures are not
                        // enough: ZIP 2006 requires this signed balance >= 0.
                        assert_eq!(*original.orchard().value_sum(), (1_980_000, true));
                        assert!(
                            matches!(result, Err(SpendError::OrchardInflow)),
                            "{network:?}/{branch:?}: expected typed Orchard refusal, got {:?}",
                            result.map(|_| ())
                        );
                        let native =
                            measure_original(network, 2, destination, original, None, None)
                                .unwrap();
                        assert_eq!(native["admitted"], false);
                        assert_eq!(native["stage"], "review");
                        assert_eq!(native["cause"], "OrchardInflow");
                    } else {
                        assert!(
                            result.is_ok(),
                            "{network:?}/{branch:?}/{destination:?}: {:?}",
                            result.err()
                        );
                    }
                }
            }
        }
    }

    #[test]
    fn historical_orchard_inflow_capture_is_kept_but_never_admitted() {
        let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/sapling-self-only");
        let manifest: Value =
            serde_json::from_slice(&std::fs::read(root.join("manifest.json")).unwrap()).unwrap();
        let files = manifest["files"].as_array().unwrap();
        assert_eq!(files.len(), 18);
        for file in files {
            let bytes = std::fs::read(root.join(file["path"].as_str().unwrap())).unwrap();
            assert_eq!(file["bytes"], bytes.len());
            assert_eq!(file["sha256"], hex::encode(Sha256::digest(&bytes)));
        }
        let original =
            Pczt::parse(&std::fs::read(root.join("orchard/original.pczt")).unwrap()).unwrap();
        assert_eq!(*original.orchard().value_sum(), (1_980_000, true));
        let bytes = std::fs::read(root.join("orchard/public-response.cbor")).unwrap();
        let request = public_case_request("orchard").unwrap();
        let response = retained_response_facts::structural_response(&bytes, &request);
        assert_eq!(response.children()[0].signatures().len(), 4);
        assert_eq!(response.sapling_proof_keys().len(), 2);
        assert!(vault_protocol::signing_round::SigningRoundResponse::decode(&bytes).is_err());
        // Pin the historical request's exact policy refusal independently of
        // the response helper, rather than accepting any unrelated error.
        let mut words = [0; 24];
        words[23] = 102;
        let export = VaultDraft::restore_for_network(&words, NetworkId::Testnet)
            .unwrap()
            .complete_restore()
            .unwrap()
            .account_export()
            .unwrap();
        assert!(matches!(
            vault_core::signing_account::SigningAccountContext::from_account_export(&export)
                .unwrap()
                .validate_member(
                    SpendPolicy::provisional(NetworkId::Testnet),
                    request.children()[0].request(),
                    vault_core::spend::SpendScope::Single
                ),
            Err(vault_core::spend::SpendError::OrchardInflow)
        ));
        // Frozen cryptographic evidence is not a current admissible request:
        // preparation refuses its Orchard inflow before response application.
        assert!(verify_public_case_response("orchard", &bytes).is_err());
        assert_no_sapling_pgk(
            &Pczt::parse(&std::fs::read(root.join("orchard/sanitized-checkpoint.pczt")).unwrap())
                .unwrap(),
        )
        .unwrap();
    }

    #[test]
    fn pinned_public_vectors_bind_the_original_and_refuse_changed_signatures() {
        for destination in ["sapling", "ironwood", "external-ironwood"] {
            let request = public_case_request(destination).unwrap();
            let original = load_public_fixture(destination, "original.pczt").unwrap();
            let mut words = [0; 24];
            words[23] = 102;
            let export = VaultDraft::restore_for_network(&words, NetworkId::Testnet)
                .unwrap()
                .complete_restore()
                .unwrap()
                .account_export()
                .unwrap();
            let account = SigningAccountContext::from_account_export(&export).unwrap();
            let prepared = prepare_request(
                &account,
                public_fixture_policy(&original).unwrap(),
                request.clone(),
                product_limits(),
            )
            .unwrap();
            let bytes = public_case_response(destination, &request, prepared.review().binding())
                .unwrap()
                .encode_sensitive()
                .unwrap();
            let receipt = verify_public_case_response(destination, &bytes).unwrap();
            assert_eq!(receipt.child_count, 1);
            assert!(receipt.signature_count >= 2);
            let mut response =
                vault_protocol::signing_round::SigningRoundResponse::decode(&bytes).unwrap();
            // A signature mutation is encoded through the public constructor;
            // all headers and the complete scoped-key list remain unchanged.
            let mut signatures = response.children()[0].signatures().to_vec();
            signatures[0].signature[0] ^= 1;
            let keys = response
                .sapling_proof_keys()
                .iter()
                .map(|k| {
                    vault_protocol::ScopedSaplingProofKey::from_bytes(k.scope(), k.key_bytes())
                        .unwrap()
                })
                .collect();
            response =
                vault_protocol::signing_round::SigningRoundResponse::new_with_sapling_proof_keys(
                    &request,
                    response.aggregate_review_hash(),
                    vec![vault_protocol::signing_round::SigningRoundResponseItem::new(signatures)],
                    keys,
                )
                .unwrap();
            assert!(
                verify_public_case_response(destination, &response.encode_sensitive().unwrap())
                    .is_err()
            );
            assert!(
                verify_public_case_response(
                    destination,
                    &load_public_fixture(destination, "public-response.cbor").unwrap()
                )
                .is_err()
            );
            if destination != "external-ironwood" {
                assert_no_sapling_pgk(
                    &Pczt::parse(
                        &load_public_fixture(destination, "sanitized-checkpoint.pczt").unwrap(),
                    )
                    .unwrap(),
                )
                .unwrap();
            }
        }
    }

    #[test]
    fn sapling_parent_note_is_consumed_only_within_the_current_request() {
        let network = NetworkId::Testnet;
        let parent = build_public(network, 1, Destination::Sapling).unwrap();
        let dfvk = zcash_keys::keys::sapling::spending_key(
            &SYNTHETIC_VAULT_SEED,
            Network::TestNetwork.network_type().coin_type(),
            zip32::AccountId::ZERO,
        )
        .to_diversifiable_full_viewing_key();
        let mut selected = None;
        pczt::roles::verifier::Verifier::new(parent.clone())
            .with_sapling::<String, _>(|bundle| {
                for (index, output) in bundle.outputs().iter().enumerate() {
                    if output.value().unwrap().inner() > 0 {
                        let recipient = output.recipient().unwrap();
                        let external =
                            dfvk.diversified_address(*recipient.diversifier()) == Some(recipient);
                        let note = Note::from_parts(
                            recipient,
                            output.value().unwrap(),
                            Rseed::AfterZip212(output.rseed().unwrap()),
                        );
                        selected = Some((
                            index,
                            note,
                            if external {
                                dfvk.fvk().clone()
                            } else {
                                dfvk.to_internal_fvk()
                            },
                        ));
                    }
                }
                Ok(())
            })
            .unwrap();
        let (parent_index, note, fvk) = selected.unwrap();
        let child =
            build_notes(network, 1, Destination::Ironwood, Some(vec![(fvk, note)])).unwrap();
        let mut words = [0; 24];
        words[23] = 102;
        let material = || {
            VaultDraft::restore_for_network(&words, network)
                .unwrap()
                .complete_restore()
                .unwrap()
        };
        let export = material().account_export().unwrap();
        let identity = material().process_viewing_identity().unwrap();
        let account = SigningAccountContext::from_account_export(&export).unwrap();
        let requests: Vec<_> = [parent, child]
            .into_iter()
            .enumerate()
            .map(|(i, pczt)| {
                SigningRequest::new(
                    RequestId::new([i as u8 + 1; 32]),
                    network,
                    export.account_commitment,
                    signer_view_bytes(&pczt.serialize().unwrap()).unwrap(),
                )
                .unwrap()
            })
            .collect();
        let current = SigningRoundRequest::new(
            LogicalOperationId::new([0x79; 32]),
            network,
            export.account_commitment,
            requests
                .iter()
                .enumerate()
                .map(|(i, r)| SigningRoundRequestChild::new(i as u32, r.clone()))
                .collect(),
        )
        .unwrap();
        let native = identity
            .prepare_signing_request(
                SpendPolicy::provisional(network),
                current.clone(),
                product_limits(),
            )
            .unwrap();
        let pure = prepare_request(
            &account,
            SpendPolicy::provisional(network),
            current.clone(),
            product_limits(),
        )
        .unwrap();
        assert_eq!(native.review(), pure.review());
        let [intermediate] = native.review().verified_intermediates() else {
            panic!("one current Sapling dependency")
        };
        assert_eq!(intermediate.parent_ordinal(), 0);
        assert_eq!(intermediate.pool(), PoolId::Sapling);
        assert_eq!(intermediate.action_index(), parent_index as u32);
        let binding = native.review().binding();
        let operation = native.approve(binding).unwrap();
        let lease = *operation.lease_bytes();
        let completed = material().finish_signing_round(operation, &lease).unwrap();
        pure.verify_response(completed.canonical_response())
            .unwrap();

        let independent = SigningRoundRequest::new(
            LogicalOperationId::new([0x7a; 32]),
            network,
            export.account_commitment,
            vec![SigningRoundRequestChild::new(0, requests[1].clone())],
        )
        .unwrap();
        let native = identity
            .prepare_signing_request(
                SpendPolicy::provisional(network),
                independent.clone(),
                product_limits(),
            )
            .unwrap();
        let pure = prepare_request(
            &account,
            SpendPolicy::provisional(network),
            independent.clone(),
            product_limits(),
        )
        .unwrap();
        assert_eq!(native.review(), pure.review());
        assert!(native.review().verified_intermediates().is_empty());
        assert_eq!(native.member_reviews().next().unwrap().0, 0);
        assert!(
            pure.verify_response(completed.canonical_response())
                .is_err()
        );
        let pure = prepare_request(
            &account,
            SpendPolicy::provisional(network),
            independent.clone(),
            product_limits(),
        )
        .unwrap();
        let binding = native.review().binding();
        let operation = native.approve(binding).unwrap();
        let lease = *operation.lease_bytes();
        let completed = material().finish_signing_round(operation, &lease).unwrap();
        let verified = pure
            .verify_response(completed.canonical_response())
            .unwrap();
        assert_eq!(
            verified.response().round_digest(),
            independent.round_digest()
        );
    }

    #[test]
    fn admitted_self_destinations_apply_original_signatures_without_persisting_proof_keys() {
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            for destination in [Destination::Sapling, Destination::Ironwood] {
                let result = measure(network, 2, destination, None).unwrap();
                assert_eq!(result["admitted"], true, "{result}");
                assert_eq!(result["scopes"], 2);
                assert_eq!(result["pgkPersisted"], false);
                assert_eq!(result["proofGenerated"], false);
            }
        }
    }
}

#[cfg(test)]
mod recovery;
