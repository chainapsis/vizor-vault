//! Public synthetic admission vectors for opaque zero Orchard-family outputs
//! beside a positive Sapling input, including same-Action counterparts.
//! No proofs, private fixture keys, or product-only test hooks are used.

use incrementalmerkletree::Retention;
use orchard::keys::{FullViewingKey, Scope, SpendingKey};
use pasta_curves::group::ff::PrimeField;
use pczt::{
    Pczt,
    roles::{creator::Creator, io_finalizer::IoFinalizer, updater::Updater, verifier::Verifier},
};
use rand::{SeedableRng, rngs::StdRng};
use serde_json::{Value, json};
use shardtree::{ShardTree, store::memory::MemoryShardStore};
use vault_core::{
    signing_account::SigningAccountContext,
    signing_round_verification::{SigningRoundLimits, SigningRoundPrepareError, prepare_request},
    spend::{
        InputAuthorization, ReviewPool, SpendError, SpendMemoKind, SpendPolicy, SpendScope,
        ValidatedSpend,
    },
};
use vault_protocol::{
    NetworkId, PoolId, RequestId, SigningRequest,
    logical_manifest::LogicalOperationId,
    signing_round::{SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse},
};
use vault_store::native_vault::VaultDraft;
use vault_test_host::fixture::{
    SYNTHETIC_VAULT_SEED, signer_view_bytes, synthetic_nu6_3_target_height,
};
use zcash_client_backend::fees::StandardFeeRule;
use zcash_note_encryption::Domain;
use zcash_primitives::transaction::builder::{BuildConfig, Builder, BundlePadding};
use zcash_protocol::{
    consensus::{Network, NetworkConstants, Parameters},
    memo::MemoBytes,
    value::Zatoshis,
};

const INPUT: u64 = 1_000_000;

fn viewing_key() -> FullViewingKey {
    FullViewingKey::from(
        &SpendingKey::from_zip32_seed(
            &SYNTHETIC_VAULT_SEED,
            Network::TestNetwork.network_type().coin_type(),
            zip32::AccountId::ZERO,
        )
        .unwrap(),
    )
}

fn orchard_notes(
    fvk: &FullViewingKey,
    scope: Scope,
    count: usize,
    ironwood: bool,
) -> Vec<(orchard::Note, orchard::tree::MerklePath)> {
    let version = if ironwood {
        orchard::bundle::BundleVersion::ironwood_v3()
    } else {
        orchard::bundle::BundleVersion::orchard_v3()
    };
    let mut funding = orchard::builder::Builder::new(
        orchard::builder::BundleType::DEFAULT,
        version,
        version.default_flags(),
        orchard::Anchor::empty_tree(),
    )
    .unwrap();
    for index in 0..count {
        let recipient = fvk.address_at(71 + index as u32, scope);
        if ironwood {
            funding
                .add_output(
                    None,
                    recipient,
                    orchard::value::NoteValue::from_raw(INPUT),
                    MemoBytes::empty().into_bytes(),
                )
                .unwrap();
        } else {
            funding
                .add_change_output(
                    fvk.clone(),
                    None,
                    recipient,
                    orchard::value::NoteValue::from_raw(INPUT),
                    MemoBytes::empty().into_bytes(),
                )
                .unwrap();
        }
    }
    let (bundle, metadata) = funding
        .build::<i64>(&mut StdRng::from_seed([0x91; 32]))
        .unwrap()
        .unwrap();
    let notes: Vec<_> = (0..count)
        .map(|index| {
            let action = &bundle.actions()[metadata.output_action_index(index).unwrap()];
            let incoming = fvk.to_ivk(scope).prepare();
            if ironwood {
                zcash_note_encryption::try_note_decryption(
                    &orchard::note_encryption::IronwoodDomain::for_action(action),
                    &incoming,
                    action,
                )
            } else {
                zcash_note_encryption::try_note_decryption(
                    &orchard::note_encryption::OrchardDomain::for_action(action),
                    &incoming,
                    action,
                )
            }
            .unwrap()
            .0
        })
        .collect();
    let mut tree = ShardTree::<_, 32, 16>::new(MemoryShardStore::<_, u32>::empty(), 100);
    for note in &notes {
        let cmx: orchard::note::ExtractedNoteCommitment = note.commitment().into();
        tree.append(
            orchard::tree::MerkleHashOrchard::from_cmx(&cmx),
            Retention::Marked,
        )
        .unwrap();
    }
    tree.checkpoint(1).unwrap();
    notes
        .into_iter()
        .enumerate()
        .map(|(index, note)| {
            (
                note,
                tree.witness_at_checkpoint_depth((index as u64).into(), 0)
                    .unwrap()
                    .unwrap()
                    .into(),
            )
        })
        .collect()
}

#[derive(Clone, Copy)]
enum Layout {
    Standard,
    Substitution,
    ExtraZero,
    DummyPadding,
    Inflow,
    IronwoodComplete,
    IronwoodOpaque,
}

fn build(scope: Scope, substitution: bool) -> Pczt {
    build_with_extra(scope, substitution, false)
}

fn build_with_extra(scope: Scope, substitution: bool, extra_zero: bool) -> Pczt {
    let layout = if substitution {
        Layout::Substitution
    } else if extra_zero {
        Layout::ExtraZero
    } else {
        Layout::Standard
    };
    build_scenario(scope, 1, true, viewing_key(), layout)
}

fn build_scenario(
    scope: Scope,
    positive_inputs: usize,
    with_sapling: bool,
    input_fvk: FullViewingKey,
    layout: Layout,
) -> Pczt {
    let target = synthetic_nu6_3_target_height(NetworkId::Testnet).unwrap();
    let sk = zcash_keys::keys::sapling::spending_key(
        &SYNTHETIC_VAULT_SEED,
        Network::TestNetwork.network_type().coin_type(),
        zip32::AccountId::ZERO,
    )
    .to_diversifiable_full_viewing_key();
    let snote = sapling::Note::from_parts(
        sk.default_address().1,
        sapling::value::NoteValue::from_raw(INPUT),
        sapling::Rseed::AfterZip212([0x92; 32]),
    );
    let leaf = sapling::Node::from_cmu(&snote.cmu());
    let mut tree =
        ShardTree::<_, 32, 16>::new(MemoryShardStore::<sapling::Node, u32>::empty(), 100);
    tree.append(leaf, Retention::Marked).unwrap();
    tree.checkpoint(target - 1).unwrap();
    let spath = tree
        .witness_at_checkpoint_depth(0.into(), 0)
        .unwrap()
        .unwrap();
    let ironwood = matches!(layout, Layout::IronwoodComplete | Layout::IronwoodOpaque);
    let notes = orchard_notes(&input_fvk, scope, positive_inputs, ironwood);
    let orchard_anchor = notes[0].1.root(notes[0].0.commitment().into());
    let zero_change = matches!(
        layout,
        Layout::Substitution | Layout::ExtraZero | Layout::Inflow
    );
    let inflow = if matches!(layout, Layout::Inflow) {
        INPUT / 2
    } else {
        0
    };
    let dummy_padding = matches!(layout, Layout::DummyPadding);
    let orchard_actions = (positive_inputs
        + if dummy_padding {
            0
        } else {
            1 + usize::from(zero_change)
        })
    .max(2);
    let fee = 5_000
        * (orchard_actions + if with_sapling { 2 } else { 0 } + usize::from(dummy_padding)) as u64;
    let total = INPUT * positive_inputs as u64;
    let mut builder = Builder::new(
        Network::TestNetwork,
        target.into(),
        BuildConfig::Standard {
            sapling_anchor: with_sapling.then(|| spath.root(leaf).into()),
            orchard_anchor: (!ironwood).then_some(orchard_anchor),
            ironwood_anchor: ironwood.then_some(orchard_anchor),
            orchard_padding: BundlePadding::DEFAULT,
            ironwood_padding: BundlePadding::DEFAULT,
        },
    );
    if with_sapling {
        builder
            .add_sapling_spend::<StandardFeeRule>(sk.fvk().clone(), snote, spath)
            .unwrap();
        for (index, recipient) in [sk.default_address().1, sk.change_address().1]
            .into_iter()
            .enumerate()
        {
            builder
                .add_sapling_output::<StandardFeeRule>(
                    None,
                    recipient,
                    Zatoshis::from_u64(if index == 0 { INPUT - fee - inflow } else { 0 }).unwrap(),
                    MemoBytes::empty(),
                )
                .unwrap();
        }
    }
    for (note, path) in notes {
        if ironwood {
            builder
                .add_ironwood_spend::<StandardFeeRule>(input_fvk.clone(), note, path)
                .unwrap();
        } else {
            builder
                .add_orchard_spend::<StandardFeeRule>(input_fvk.clone(), note, path)
                .unwrap();
        }
    }
    let recipient = transparent::address::TransparentAddress::PublicKeyHash([0x95; 20]);
    if dummy_padding {
        builder
            .add_transparent_output(
                &recipient,
                Zatoshis::from_u64(total - if with_sapling { 0 } else { fee }).unwrap(),
            )
            .unwrap();
    } else if ironwood {
        for (index, amount) in [total, 0].into_iter().enumerate() {
            builder
                .add_ironwood_output::<StandardFeeRule>(
                    None,
                    viewing_key().address_at(72 + index as u32, Scope::External),
                    Zatoshis::from_u64(amount).unwrap(),
                    MemoBytes::empty(),
                )
                .unwrap();
        }
    } else {
        builder
            .add_orchard_change_output::<StandardFeeRule>(
                viewing_key(),
                None,
                viewing_key().address_at(72u32, Scope::External),
                Zatoshis::from_u64(total + inflow - if with_sapling { 0 } else { fee }).unwrap(),
                MemoBytes::empty(),
            )
            .unwrap();
        if zero_change {
            builder
                .add_orchard_change_output::<StandardFeeRule>(
                    viewing_key(),
                    None,
                    viewing_key().address_at(74u32, Scope::External),
                    Zatoshis::ZERO,
                    MemoBytes::empty(),
                )
                .unwrap();
        }
    }
    let built = builder
        .build_for_pczt(StdRng::from_seed([0x93; 32]), &StandardFeeRule::Zip317)
        .unwrap();
    let created = Creator::build_from_parts(built.pczt_parts).unwrap();
    let created = if ironwood {
        let mut w = wire(&created);
        for action in w["ironwood"]["actions"].as_array_mut().unwrap() {
            action["output"]["enc_ciphertext"] =
                if action["output"]["value"] == 0 && matches!(layout, Layout::IronwoodOpaque) {
                    json!({"Encrypted": vec![0x42u8; 580]})
                } else {
                    json!({"MemoPlaintext": [246]})
                };
        }
        parse(w)
    } else if dummy_padding {
        let mut w = wire(&created);
        w["transparent"]["outputs"][0]["user_address"] = json!(
            zcash_keys::address::Address::Transparent(recipient).encode(&Network::TestNetwork)
        );
        for action in w["orchard"]["actions"].as_array_mut().unwrap() {
            if action["spend"]["value"] == INPUT {
                action["output"]["enc_ciphertext"] = json!({"MemoPlaintext": [246]});
            }
        }
        parse(w)
    } else {
        created
    };
    let finalized = IoFinalizer::new(created).finalize_io().unwrap();
    if ironwood {
        let mut w = wire(&finalized);
        for action in w["ironwood"]["actions"].as_array_mut().unwrap() {
            if action["output"]["value"] != 0 || matches!(layout, Layout::IronwoodComplete) {
                action["output"]["enc_ciphertext"] = json!({"MemoPlaintext": [246]});
            }
        }
        parse(w)
    } else if dummy_padding {
        // IO finalization expands MemoPlaintext before signing its real dummy.
        // Restore only the equivalent known plaintext representation. The
        // dummy's actual signature is checked against this result below.
        let mut w = wire(&finalized);
        for action in w["orchard"]["actions"].as_array_mut().unwrap() {
            if action["spend"]["value"] == INPUT {
                action["output"]["enc_ciphertext"] = json!({"MemoPlaintext": [246]});
            }
        }
        parse(w)
    } else {
        finalized
    }
}

fn wire(pczt: &Pczt) -> Value {
    serde_json::to_value(pczt::v2::Pczt::try_from(pczt.clone()).unwrap()).unwrap()
}
fn parse(wire: Value) -> Pczt {
    let wire: pczt::v2::Pczt = serde_json::from_value(wire).unwrap();
    Pczt::parse(&wire.serialize()).unwrap()
}
fn candidate(pczt: &Pczt) -> usize {
    let indices: Vec<_> = pczt
        .orchard()
        .actions()
        .iter()
        .enumerate()
        .filter_map(|(i, a)| (a.output().value() == &Some(0)).then_some(i))
        .collect();
    assert_eq!(
        indices.len(),
        1,
        "one zero-output candidate under the action bound"
    );
    indices[0]
}
fn complete_except(pczt: &Pczt, candidate: usize) -> Value {
    let mut w = wire(pczt);
    for (i, action) in w["orchard"]["actions"]
        .as_array_mut()
        .unwrap()
        .iter_mut()
        .enumerate()
    {
        if i != candidate {
            action["output"]["enc_ciphertext"] = json!({"MemoPlaintext": [246]});
        }
    }
    w
}
fn request(pczt: &Pczt) -> (SigningAccountContext, SigningRequest) {
    let mut words = [0; 24];
    words[23] = 102;
    let export = VaultDraft::restore_for_network(&words, NetworkId::Testnet)
        .unwrap()
        .complete_restore()
        .unwrap()
        .account_export()
        .unwrap();
    let request = SigningRequest::new(
        RequestId::new([0x94; 32]),
        NetworkId::Testnet,
        export.account_commitment,
        pczt.clone().serialize().unwrap(),
    )
    .unwrap();
    (
        SigningAccountContext::from_account_export(&export).unwrap(),
        request,
    )
}
fn validate(pczt: &Pczt) -> Result<ValidatedSpend, SpendError> {
    let (account, request) = request(pczt);
    account.validate_member(
        SpendPolicy::provisional(NetworkId::Testnet),
        &request,
        SpendScope::Single,
    )
}
fn opaque(pczt: &Pczt) -> Pczt {
    let index = candidate(pczt);
    let mut w = complete_except(pczt, index);
    w["orchard"]["actions"][index]["output"]["enc_ciphertext"] =
        json!({"Encrypted": vec![0x42u8; 580]});
    parse(w)
}
fn encrypted_memo(pczt: &Pczt, memo: [u8; 512]) -> Pczt {
    let index = candidate(pczt);
    let mut encrypted = None;
    Verifier::new(pczt.clone())
        .with_orchard::<String, _>(|bundle| {
            let action = &bundle.actions()[index];
            let note = orchard::Note::from_parts(
                action.output().recipient().unwrap(),
                orchard::value::NoteValue::from_raw(0),
                orchard::note::Rho::from_bytes(&action.spend().nullifier().to_bytes()).unwrap(),
                action.output().rseed().unwrap(),
                *action.spend().note_version(),
            )
            .unwrap();
            let encryption = orchard::note_encryption::OrchardNoteEncryption::new(None, note, memo);
            encrypted = Some((
                encryption.encrypt_note_plaintext(),
                orchard::note_encryption::OrchardDomain::epk_bytes(encryption.epk()).0,
            ));
            Ok(())
        })
        .unwrap();
    let (ciphertext, epk) = encrypted.unwrap();
    let mut w = complete_except(pczt, index);
    w["orchard"]["actions"][index]["output"]["enc_ciphertext"] =
        json!({"Encrypted": ciphertext.to_vec()});
    w["orchard"]["actions"][index]["output"]["ephemeral_key"] = json!(epk);
    let encrypted = parse(w);
    // The public SDK must actually recover this exact memo before the native
    // admission assertion can call it recoverable; raw bytes stay Encrypted.
    let compact =
        Pczt::parse(&signer_view_bytes(&encrypted.clone().serialize().unwrap()).unwrap()).unwrap();
    let mut stripped = memo.to_vec();
    while stripped.last() == Some(&0) {
        stripped.pop();
    }
    assert_eq!(
        wire(&compact)["orchard"]["actions"][index]["output"]["enc_ciphertext"],
        json!({"MemoPlaintext": stripped})
    );
    encrypted
}

fn round_request(child: SigningRequest) -> SigningRoundRequest {
    SigningRoundRequest::new(
        LogicalOperationId::new([0x96; 32]),
        child.network,
        child.account_commitment,
        vec![SigningRoundRequestChild::new(0, child)],
    )
    .unwrap()
}

fn limits() -> SigningRoundLimits {
    SigningRoundLimits::new(2, 256, 64, 128 * 1024, 2).unwrap()
}

// Verify the native response before applying its signatures to a separate copy
// of the ORIGINAL host PCZT. Neither proving nor fixture-key signing substitutes
// for the actual Vault signing-round implementation here.
fn assert_native_original_signatures(original: &Pczt, compact: bool) {
    let bytes = original.clone().serialize().unwrap();
    let original_sighash = pczt::roles::signer::Signer::new(original.clone())
        .unwrap()
        .shielded_sighash();
    let original_txid = vault_test_host::fixture::effect_hash(&bytes).unwrap();
    let retained = if compact {
        Pczt::parse(&signer_view_bytes(&bytes).unwrap()).unwrap()
    } else {
        original.clone()
    };
    let (account, child) = request(&retained);
    let request = round_request(child);
    let snapshot = request.clone();
    let mut words = [0; 24];
    words[23] = 102;
    let material = VaultDraft::restore_for_network(&words, NetworkId::Testnet)
        .unwrap()
        .complete_restore()
        .unwrap();
    let identity = material.process_viewing_identity().unwrap();
    let policy = SpendPolicy::provisional(NetworkId::Testnet);
    let prepared = identity
        .prepare_signing_request(policy, request.clone(), limits())
        .unwrap();
    let expected_signatures = prepared
        .member_reviews()
        .next()
        .unwrap()
        .1
        .payment()
        .unwrap()
        .required_signatures
        .len();
    let binding = prepared.review().binding();
    let operation = prepared.approve(binding).unwrap();
    let lease = *operation.lease_bytes();
    let completed = material.finish_signing_round(operation, &lease).unwrap();
    let verified = prepare_request(&account, policy, request.clone(), limits())
        .unwrap()
        .verify_response(completed.canonical_response())
        .unwrap();
    let response = verified.response();
    assert_eq!(
        response.children()[0].signatures().len(),
        expected_signatures
    );
    assert!(
        response.children()[0]
            .signatures()
            .iter()
            .any(|sig| sig.pool == PoolId::Orchard)
    );
    assert_eq!(snapshot, request);
    let signed = apply_original_response(original.clone(), response);
    assert_eq!(
        pczt::roles::signer::Signer::new(signed.clone())
            .unwrap()
            .shielded_sighash(),
        original_sighash
    );
    assert_eq!(
        vault_test_host::fixture::effect_hash(&signed.serialize().unwrap()).unwrap(),
        original_txid
    );
    assert_eq!(original.clone().serialize().unwrap(), bytes);
}

fn apply_original_response(original: Pczt, response: &SigningRoundResponse) -> Pczt {
    let dfvk = zcash_keys::keys::sapling::spending_key(
        &SYNTHETIC_VAULT_SEED,
        Network::TestNetwork.network_type().coin_type(),
        zip32::AccountId::ZERO,
    )
    .to_diversifiable_full_viewing_key();
    let working = Updater::new(original)
        .update_sapling_with(|mut bundle| {
            for index in 0..bundle.bundle().spends().len() {
                let raw = response
                    .sapling_proof_keys()
                    .iter()
                    .find(|key| key.scope() == vault_protocol::SaplingProofKeyScope::External)
                    .unwrap()
                    .key_bytes();
                assert_eq!(&raw[..32], &dfvk.fvk().vk.ak.to_bytes());
                let nsk = Option::from(<_ as PrimeField>::from_repr(raw[32..].try_into().unwrap()))
                    .unwrap();
                let key = sapling::ProofGenerationKey {
                    ak: dfvk.fvk().vk.ak.clone(),
                    nsk,
                };
                assert_eq!(key.to_viewing_key().nk, dfvk.fvk().vk.nk);
                bundle.update_spend_with(index, |mut spend| spend.set_proof_generation_key(key))?;
            }
            Ok(())
        })
        .unwrap()
        .finish();
    let mut signing = pczt::roles::signer::Signer::new(working).unwrap();
    for signature in response.children()[0].signatures() {
        match signature.pool {
            PoolId::Sapling => signing.apply_sapling_signature(
                signature.action_index as usize,
                signature.signature.into(),
            ),
            PoolId::Orchard => signing.apply_orchard_signature(
                signature.action_index as usize,
                signature.signature.into(),
            ),
            PoolId::Ironwood | PoolId::Transparent => {
                panic!("unexpected counterpart response pool")
            }
        }
        .unwrap();
    }
    signing.finish()
}

#[test]
fn unrecoverable_external_required_counterpart_retains_opacity_and_original_request() {
    let pczt = opaque(&build(Scope::External, false));
    let index = candidate(&pczt);
    let action = &pczt.orchard().actions()[index];
    assert_eq!(
        wire(&pczt)["orchard"]["actions"][index]["spend"]["value"],
        INPUT
    );
    assert!(action.spend().spend_auth_sig().is_none());
    Verifier::new(pczt.clone())
        .with_orchard::<String, _>(|bundle| {
            let action = &bundle.actions()[index];
            assert_eq!(
                viewing_key().scope_for_address(&action.spend().recipient().unwrap()),
                Some(Scope::External)
            );
            bundle.verify_cross_address_restriction().unwrap();
            action.verify_cv_net().unwrap();
            action
                .output()
                .verify_note_commitment(action.spend())
                .unwrap();
            Ok(())
        })
        .unwrap();
    let (account, request) = request(&pczt);
    let original = request.clone();
    let admitted = account
        .validate_member(
            SpendPolicy::provisional(NetworkId::Testnet),
            &request,
            SpendScope::Single,
        )
        .expect("verified same-Action unrecoverable Orchard counterpart must be admitted");
    assert_eq!(request, original);
    assert_eq!(pczt.clone().serialize().unwrap(), request.pczt());
    let review = admitted.review();
    assert_eq!(
        review
            .opaque_zero_outputs
            .iter()
            .find(|count| count.pool == ReviewPool::Orchard)
            .unwrap()
            .count,
        1
    );
    assert!(
        !review
            .outputs
            .iter()
            .any(|out| out.pool == ReviewPool::Orchard && out.action_index == index as u32)
    );
    assert!(
        review
            .inputs
            .iter()
            .any(|input| input.pool == ReviewPool::Orchard
                && input.action_index == index as u32
                && input.authorization == InputAuthorization::Required)
    );
    assert_native_original_signatures(&pczt, false);
}

#[test]
fn recoverable_empty_ciphertext_is_complete_review_not_opaque() {
    let pczt = encrypted_memo(
        &build(Scope::External, false),
        MemoBytes::empty().into_bytes(),
    );
    let index = candidate(&pczt);
    let admitted =
        validate(&pczt).expect("recoverable empty counterpart needs complete ordinary review");
    assert!(
        admitted
            .review()
            .opaque_zero_outputs
            .iter()
            .all(|count| count.pool != ReviewPool::Orchard)
    );
    let output = admitted
        .review()
        .outputs
        .iter()
        .find(|out| out.pool == ReviewPool::Orchard && out.action_index == index as u32)
        .unwrap();
    assert_eq!(output.memo_kind, SpendMemoKind::Empty);
    assert_eq!(
        output.memo.as_deref(),
        Some(MemoBytes::empty().as_array().as_slice())
    );
}

#[test]
fn recoverable_nonempty_encrypted_counterpart_is_refused() {
    let mut memo = [0; 512];
    memo[..9].copy_from_slice(b"synthetic");
    let pczt = encrypted_memo(&build(Scope::External, false), memo);
    assert_commitment_reason(
        &pczt,
        &custom_reason(format!(
            "action {}: nonempty recovered Sapling-funded padding memo",
            candidate(&pczt)
        )),
    );
}

#[test]
fn supplied_plaintext_keeps_empty_text_and_arbitrary_review() {
    let original = build(Scope::External, false);
    let index = candidate(&original);
    for (memo, kind) in [
        (vec![246], SpendMemoKind::Empty),
        (b"synthetic".to_vec(), SpendMemoKind::Text),
        (vec![255, 1], SpendMemoKind::Arbitrary),
    ] {
        let mut expected = memo.clone();
        expected.resize(512, 0);
        let mut w = complete_except(&original, index);
        w["orchard"]["actions"][index]["output"]["enc_ciphertext"] = json!({"MemoPlaintext": memo});
        let pczt = parse(w);
        let admitted = validate(&pczt).expect("supplied complete plaintext must preserve review");
        let output = admitted
            .review()
            .outputs
            .iter()
            .find(|out| out.pool == ReviewPool::Orchard && out.action_index == index as u32)
            .unwrap();
        assert_eq!(output.memo_kind, kind);
        assert_eq!(output.memo.as_deref(), Some(expected.as_slice()));
        assert!(admitted.review().opaque_zero_outputs.is_empty());
    }
}

#[test]
fn nonpositive_opaque_action_is_padding_beside_a_complete_positive_action() {
    let original = build(Scope::External, true);
    let mut w = wire(&original);
    let actions = w["orchard"]["actions"].as_array_mut().unwrap();
    assert_eq!(actions.len(), 3);
    let mut positives = 0;
    let mut opaque = 0;
    for action in actions {
        if action["spend"]["value"] == INPUT {
            positives += 1;
            assert_eq!(action["output"]["value"], 0);
            action["output"]["enc_ciphertext"] = json!({"MemoPlaintext": [246]});
        } else if action["output"]["value"] == 0 {
            opaque += 1;
            assert_eq!(action["spend"]["value"], 0);
            action["output"]["enc_ciphertext"] = json!({"Encrypted": vec![0x42u8; 580]});
        } else {
            action["output"]["enc_ciphertext"] = json!({"MemoPlaintext": [246]});
        }
    }
    assert_eq!((positives, opaque), (1, 1));
    assert_opaque_padding_admitted(&parse(w), ReviewPool::Orchard, 1);
}

#[test]
fn internal_scope_counterpart_is_admitted_as_padding() {
    assert_opaque_padding_admitted(
        &opaque(&build(Scope::Internal, false)),
        ReviewPool::Orchard,
        1,
    );
}

#[test]
fn opaque_padding_cannot_declare_a_user_address() {
    let pczt = opaque(&build(Scope::External, false));
    let index = candidate(&pczt);
    let address = orchard::Address::from_raw_address_bytes(
        pczt.orchard().actions()[index]
            .output()
            .recipient()
            .as_ref()
            .unwrap(),
    )
    .unwrap();
    let encoded =
        zcash_keys::address::UnifiedAddress::from_receivers(Some(address), None, None, None, None)
            .unwrap()
            .encode(&Network::TestNetwork);
    let mut w = wire(&pczt);
    w["orchard"]["actions"][index]["output"]["user_address"] = json!(encoded);
    assert_refused_before_native_approval(
        parse(w),
        &custom_reason(format!(
            "action {index}: Sapling-funded padding declares a recipient"
        )),
    );
}

#[test]
fn malformed_or_missing_explicit_fields_cannot_be_recovery_failure_success() {
    let pczt = opaque(&build(Scope::External, false));
    let index = candidate(&pczt);
    for field in ["recipient", "value", "rseed"] {
        let mut w = wire(&pczt);
        w["orchard"]["actions"][index]["output"][field] = Value::Null;
        let expected = match field {
            "rseed" => custom_reason(format!(
                "action {index}: invalid note commitment: `rseed` missing for `nullifier` verification"
            )),
            "recipient" => "Verify(MissingRecipient)".to_owned(),
            _ => "invalid Sapling note facts".to_owned(),
        };
        assert_commitment_reason(&parse(w), &expected);
    }
    let mut w = wire(&pczt);
    w["orchard"]["actions"][index]["output"]["enc_ciphertext"] =
        json!({"Encrypted": vec![0x42u8; 579]});
    assert!(
        matches!(validate(&parse(w)), Err(SpendError::Parse(reason))
            if reason.starts_with("signer:") && reason.contains("InvalidEncCiphertext")),
        "malformed encrypted output length"
    );
}

#[test]
fn compact_signer_view_retains_the_unrecoverable_counterpart_without_original_mutation() {
    let original = opaque(&build(Scope::External, false));
    let bytes = original.clone().serialize().unwrap();
    let index = candidate(&original);
    let compact_bytes = signer_view_bytes(&bytes).unwrap();
    let compact = Pczt::parse(&compact_bytes).unwrap();
    let raw = wire(&original);
    let view = wire(&compact);
    let raw_action = &raw["orchard"]["actions"][index];
    let compact_action = &view["orchard"]["actions"][index];
    eprintln!(
        "counterpart presence raw cmx={} cv_net={}; compact cmx={} cv_net={}",
        !raw_action["output"]["cmx"].is_null(),
        !raw_action["cv_net"].is_null(),
        !compact_action["output"]["cmx"].is_null(),
        !compact_action["cv_net"].is_null()
    );
    assert!(compact_action["output"]["enc_ciphertext"]["Encrypted"].is_array());
    assert_eq!(original.clone().serialize().unwrap(), bytes);
    let (account, request) = request(&compact);
    let retained = request.clone();
    let admitted = account
        .validate_member(
            SpendPolicy::provisional(NetworkId::Testnet),
            &request,
            SpendScope::Single,
        )
        .expect("ordinary compact signer view must admit the same verified counterpart");
    assert_eq!(retained, request);
    assert_eq!(
        admitted
            .review()
            .opaque_zero_outputs
            .iter()
            .find(|count| count.pool == ReviewPool::Orchard)
            .unwrap()
            .count,
        1
    );
    assert_native_original_signatures(&original, true);
}

#[test]
fn positive_and_nonpositive_opaque_actions_are_both_padding() {
    let original = build_with_extra(Scope::External, false, true);
    let mut w = wire(&original);
    let actions = w["orchard"]["actions"].as_array_mut().unwrap();
    assert_eq!(actions.len(), 3);
    let mut qualifying = 0;
    let mut ineligible = 0;
    for action in actions {
        if action["output"]["value"] == 0 {
            if action["spend"]["value"] == INPUT {
                qualifying += 1;
            } else {
                ineligible += 1;
            }
            action["output"]["enc_ciphertext"] = json!({"Encrypted": vec![0x42u8; 580]});
        } else {
            action["output"]["enc_ciphertext"] = json!({"MemoPlaintext": [246]});
        }
    }
    assert_eq!((qualifying, ineligible), (1, 1));
    assert_opaque_padding_admitted(&parse(w), ReviewPool::Orchard, 2);
}

#[test]
fn supplied_nonempty_plaintext_cannot_disappear_when_recipient_is_missing() {
    let original = build(Scope::External, false);
    let index = candidate(&original);
    for memo in [b"synthetic".to_vec(), vec![255, 1]] {
        let mut w = complete_except(&original, index);
        w["orchard"]["actions"][index]["output"]["enc_ciphertext"] = json!({"MemoPlaintext": memo});
        w["orchard"]["actions"][index]["output"]["recipient"] = Value::Null;
        assert!(
            matches!(validate(&parse(w)), Err(SpendError::InvalidCommitment(reason))
            if reason.starts_with("field resolution:")),
            "missing display facts must refuse before known nonempty plaintext can be dropped"
        );
    }
}

#[test]
fn already_signed_positive_input_cannot_receive_counterpart_exception() {
    let original = opaque(&build(Scope::External, false));
    let index = candidate(&original);
    let sk = SpendingKey::from_zip32_seed(
        &SYNTHETIC_VAULT_SEED,
        Network::TestNetwork.network_type().coin_type(),
        zip32::AccountId::ZERO,
    )
    .unwrap();
    let ask = orchard::keys::SpendAuthorizingKey::from(&sk);
    let mut signer = pczt::roles::signer::Signer::new(original).unwrap();
    signer.sign_orchard(index, &ask).unwrap();
    let signed = signer.finish();
    assert!(
        signed.orchard().actions()[index]
            .spend()
            .spend_auth_sig()
            .is_some()
    );
    assert!(
        matches!(validate(&signed), Err(SpendError::InvalidCommitment(reason)) if reason.contains("owned spend already signed"))
    );
    assert_refused_before_native_approval(
        signed,
        &custom_reason(format!("action {index}: owned spend already signed")),
    );
}

#[test]
fn disclosed_dummy_key_cannot_receive_counterpart_exception() {
    let original = opaque(&build(Scope::External, false));
    let index = candidate(&original);
    let sk = SpendingKey::from_zip32_seed(
        &SYNTHETIC_VAULT_SEED,
        Network::TestNetwork.network_type().coin_type(),
        zip32::AccountId::ZERO,
    )
    .unwrap();
    let mut w = wire(&original);
    w["orchard"]["actions"][index]["spend"]["dummy_sk"] = json!(sk.to_bytes());
    assert!(
        matches!(validate(&parse(w)), Err(SpendError::InvalidCommitment(reason)) if reason.contains("dummy key disclosed"))
    );
}

#[test]
fn multiple_positive_actions_each_retain_their_own_opaque_counterpart() {
    let original = build_scenario(Scope::External, 2, true, viewing_key(), Layout::Standard);
    let mut w = wire(&original);
    let mut positive = 0;
    for action in w["orchard"]["actions"].as_array_mut().unwrap() {
        if action["spend"]["value"] == INPUT {
            positive += 1;
            assert_eq!(action["output"]["value"], 0);
            assert!(action["spend"]["spend_auth_sig"].is_null());
            action["output"]["enc_ciphertext"] = json!({"Encrypted": vec![0x42u8; 580]});
        } else {
            action["output"]["enc_ciphertext"] = json!({"MemoPlaintext": [246]});
        }
    }
    assert_eq!(positive, 2);
    let original = parse(w);
    let admitted =
        validate(&original).expect("each positive Action has its own verified counterpart");
    assert_eq!(
        admitted
            .review()
            .opaque_zero_outputs
            .iter()
            .find(|count| count.pool == ReviewPool::Orchard)
            .unwrap()
            .count,
        2
    );
    assert_native_original_signatures(&original, false);
    assert_native_original_signatures(&original, true);
}

#[test]
fn recovered_nonempty_rule_does_not_change_no_sapling_admission() {
    let original = build_scenario(Scope::External, 1, false, viewing_key(), Layout::Standard);
    let mut memo = [0; 512];
    memo[..9].copy_from_slice(b"synthetic");
    let encrypted = encrypted_memo(&original, memo);
    let index = candidate(&encrypted);
    let admitted = validate(&encrypted)
        .expect("without Sapling, existing opaque encrypted memo behavior remains");
    assert_eq!(
        admitted
            .review()
            .opaque_zero_outputs
            .iter()
            .find(|count| count.pool == ReviewPool::Orchard)
            .unwrap()
            .count,
        1
    );
    assert!(!admitted.review().outputs.iter().any(|output| output.pool == ReviewPool::Orchard && output.action_index == index as u32));
    assert!(
        !admitted
            .review()
            .inputs
            .iter()
            .any(|input| input.pool == ReviewPool::Sapling)
    );
}

fn verify_signed_dummy(pczt: &Pczt) -> usize {
    let raw = wire(pczt);
    let index = raw["orchard"]["actions"]
        .as_array()
        .unwrap()
        .iter()
        .position(|action| {
            action["spend"]["value"] == 0 && !action["spend"]["spend_auth_sig"].is_null()
        })
        .unwrap();
    let sighash = pczt::roles::signer::Signer::new(pczt.clone())
        .unwrap()
        .shielded_sighash();
    Verifier::new(pczt.clone())
        .with_orchard::<String, _>(|bundle| {
            let action = &bundle.actions()[index];
            assert!(action.spend().dummy_sk().is_none());
            assert_eq!(action.spend().value().unwrap().inner(), 0);
            action.spend().verify_nullifier(None).unwrap();
            action.spend().verify_rk(None).unwrap();
            action
                .spend()
                .rk()
                .verify(&sighash, action.spend().spend_auth_sig().as_ref().unwrap())
                .unwrap();
            action.verify_cv_net().unwrap();
            action
                .output()
                .verify_note_commitment(action.spend())
                .unwrap();
            Ok(())
        })
        .unwrap();
    index
}

#[test]
fn valid_signed_zero_dummy_is_padding_with_or_without_sapling() {
    let control = build_scenario(
        Scope::External,
        1,
        false,
        viewing_key(),
        Layout::DummyPadding,
    );
    let index = verify_signed_dummy(&control);
    let admitted = validate(&control)
        .expect("real builder dummy signature is valid under unchanged no-Sapling policy");
    assert!(
        admitted
            .review()
            .inputs
            .iter()
            .any(|input| input.pool == ReviewPool::Orchard
                && input.action_index == index as u32
                && input.authorization == InputAuthorization::PreauthorizedDummy)
    );
    assert_eq!(
        admitted
            .review()
            .opaque_zero_outputs
            .iter()
            .find(|count| count.pool == ReviewPool::Orchard)
            .unwrap()
            .count,
        1
    );
    let with_sapling = build_scenario(
        Scope::External,
        1,
        true,
        viewing_key(),
        Layout::DummyPadding,
    );
    verify_signed_dummy(&with_sapling);
    // Genuine builder dummies pay their own random receiver: upstream padding.
    assert_opaque_padding_admitted(&with_sapling, ReviewPool::Orchard, 1);
}

#[test]
fn genuinely_foreign_positive_input_cannot_qualify_for_selected_account_exception() {
    let foreign = FullViewingKey::from(
        &SpendingKey::from_zip32_seed(
            &[0x97; 64],
            Network::TestNetwork.network_type().coin_type(),
            zip32::AccountId::ZERO,
        )
        .unwrap(),
    );
    let original = opaque(&build_scenario(
        Scope::External,
        1,
        true,
        foreign.clone(),
        Layout::Standard,
    ));
    let index = candidate(&original);
    Verifier::new(original.clone())
        .with_orchard::<String, _>(|bundle| {
            let action = &bundle.actions()[index];
            assert_eq!(action.spend().value().unwrap().inner(), INPUT);
            assert_eq!(
                foreign.scope_for_address(&action.spend().recipient().unwrap()),
                Some(Scope::External)
            );
            assert!(
                viewing_key()
                    .scope_for_address(&action.spend().recipient().unwrap())
                    .is_none()
            );
            action.spend().verify_nullifier(Some(&foreign)).unwrap();
            action.spend().verify_rk(Some(&foreign)).unwrap();
            action.verify_cv_net().unwrap();
            action
                .output()
                .verify_note_commitment(action.spend())
                .unwrap();
            Ok(())
        })
        .unwrap();
    assert_commitment_reason(
        &original,
        &custom_reason("input full viewing key mismatch".to_owned()),
    );
}

#[test]
fn one_time_descriptor_is_not_accepted_on_an_orchard_counterpart() {
    let original = opaque(&build(Scope::External, false));
    let index = candidate(&original);
    let mut w = wire(&original);
    w["orchard"]["actions"][index]["spend"]["proprietary"][vault_protocol::one_time_ivk_key()] =
        json!(vec![0u8; 9]);
    assert!(matches!(
        validate(&parse(w)),
        Err(SpendError::UnsupportedShape(
            "one-time input metadata location"
        ))
    ));
}

fn custom_reason(message: String) -> String {
    format!("Custom({message:?})")
}

fn assert_commitment_reason(pczt: &Pczt, expected_reason: &str) {
    assert_eq!(
        validate(pczt).err().unwrap(),
        SpendError::InvalidCommitment(expected_reason.to_owned())
    );
}

fn assert_refused_before_native_approval(pczt: Pczt, expected_reason: &str) {
    assert_commitment_reason(&pczt, expected_reason);
    assert_native_prepare_refusal(&pczt, SigningRoundPrepareError::Binding);
}

fn assert_native_prepare_refusal(pczt: &Pczt, expected: SigningRoundPrepareError) {
    let mut words = [0; 24];
    words[23] = 102;
    let material = VaultDraft::restore_for_network(&words, NetworkId::Testnet)
        .unwrap()
        .complete_restore()
        .unwrap();
    let identity = material.process_viewing_identity().unwrap();
    let (_, child) = request(pczt);
    assert_eq!(
        identity
            .prepare_signing_request(
                SpendPolicy::provisional(NetworkId::Testnet),
                round_request(child),
                limits()
            )
            .err(),
        Some(expected),
        "invalid request cannot produce a native approval/signing operation"
    );
}

#[test]
fn changed_nullifier_commitments_or_flags_refuse_before_signing() {
    let original = opaque(&build(Scope::External, false));
    let index = candidate(&original);
    for field in ["nullifier", "cmx", "cv_net", "flags"] {
        let mut w = wire(&original);
        match field {
            "nullifier" => {
                // Another actual Action's canonical nullifier, not invalid encoding.
                let other = w["orchard"]["actions"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .enumerate()
                    .find(|(i, _)| *i != index)
                    .unwrap()
                    .1["spend"]["nullifier"]
                    .clone();
                w["orchard"]["actions"][index]["spend"]["nullifier"] = other;
            }
            "cmx" => {
                let other = w["orchard"]["actions"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .enumerate()
                    .find(|(i, _)| *i != index)
                    .unwrap()
                    .1["output"]["cmx"]
                    .clone();
                w["orchard"]["actions"][index]["output"]["cmx"] = other;
            }
            "cv_net" => {
                let other = w["orchard"]["actions"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .enumerate()
                    .find(|(i, _)| *i != index)
                    .unwrap()
                    .1["cv_net"]
                    .clone();
                w["orchard"]["actions"][index]["cv_net"] = other;
            }
            "flags" => {
                // An upstream-valid flag encoding that is not Vault's required
                // spends-and-outputs Orchard policy, rather than a pool swap.
                w["orchard"]["flags"] = json!(1);
            }
            _ => unreachable!(),
        }
        let expected = match field {
            "nullifier" | "cmx" => custom_reason(format!(
                "action {index}: invalid note commitment: output note doesn't match `cmx`"
            )),
            "cv_net" => custom_reason(format!(
                "action {index}: invalid cv_net: `cv_net` doesn't match the note values and `rcv`"
            )),
            "flags" => custom_reason("non-canonical pool flags".to_owned()),
            _ => unreachable!(),
        };
        assert_refused_before_native_approval(parse(w), &expected);
    }
}

#[test]
fn separately_owned_receiver_with_consistent_cmx_still_violates_same_action_restriction() {
    let original = opaque(&build(Scope::External, false));
    let index = candidate(&original);
    let receiver = viewing_key().address_at(999u32, Scope::External);
    let mut replacement = None;
    Verifier::new(original.clone())
        .with_orchard::<String, _>(|bundle| {
            let action = &bundle.actions()[index];
            let note = orchard::Note::from_parts(
                receiver,
                orchard::value::NoteValue::from_raw(0),
                orchard::note::Rho::from_bytes(&action.spend().nullifier().to_bytes()).unwrap(),
                action.output().rseed().unwrap(),
                *action.output().note_version(),
            )
            .unwrap();
            let cmx: orchard::note::ExtractedNoteCommitment = note.commitment().into();
            replacement = Some(cmx.to_bytes());
            Ok(())
        })
        .unwrap();
    let mut w = wire(&original);
    w["orchard"]["actions"][index]["output"]["recipient"] =
        json!(receiver.to_raw_address_bytes().to_vec());
    w["orchard"]["actions"][index]["output"]["cmx"] = json!(replacement.unwrap());
    let changed = parse(w);
    Verifier::new(changed.clone())
        .with_orchard::<String, _>(|bundle| {
            let action = &bundle.actions()[index];
            assert!(
                viewing_key()
                    .scope_for_address(&action.output().recipient().unwrap())
                    .is_some()
            );
            action.verify_cv_net().unwrap();
            action
                .output()
                .verify_note_commitment(action.spend())
                .unwrap();
            assert!(matches!(
                bundle.verify_cross_address_restriction(),
                Err(orchard::pczt::VerifyError::DisallowedCrossAddressTransfer)
            ));
            Ok(())
        })
        .unwrap();
    assert_refused_before_native_approval(changed, "Verify(DisallowedCrossAddressTransfer)");
}

#[test]
fn forged_owned_input_signature_cannot_reach_native_approval() {
    let original = opaque(&build(Scope::External, false));
    let index = candidate(&original);
    let sk = SpendingKey::from_zip32_seed(
        &SYNTHETIC_VAULT_SEED,
        Network::TestNetwork.network_type().coin_type(),
        zip32::AccountId::ZERO,
    )
    .unwrap();
    let mut signer = pczt::roles::signer::Signer::new(original).unwrap();
    signer
        .sign_orchard(index, &orchard::keys::SpendAuthorizingKey::from(&sk))
        .unwrap();
    let mut w = wire(&signer.finish());
    let byte = &mut w["orchard"]["actions"][index]["spend"]["spend_auth_sig"][63];
    *byte = json!(byte.as_u64().unwrap() ^ 1);
    let forged = parse(w);
    let sighash = pczt::roles::signer::Signer::new(forged.clone())
        .unwrap()
        .shielded_sighash();
    Verifier::new(forged.clone())
        .with_orchard::<String, _>(|bundle| {
            let spend = bundle.actions()[index].spend();
            assert!(
                spend
                    .rk()
                    .verify(&sighash, spend.spend_auth_sig().as_ref().unwrap())
                    .is_err()
            );
            Ok(())
        })
        .unwrap();
    assert_refused_before_native_approval(
        forged,
        &custom_reason(format!("action {index}: owned spend already signed")),
    );
}

fn complete_orchard_review(original: &Pczt) -> Pczt {
    let mut w = wire(original);
    for action in w["orchard"]["actions"].as_array_mut().unwrap() {
        action["output"]["enc_ciphertext"] = json!({"MemoPlaintext": [246]});
    }
    parse(w)
}

fn assert_pool_commitments_and_inputs(original: &Pczt, ironwood: bool) {
    let sighash = pczt::roles::signer::Signer::new(original.clone())
        .unwrap()
        .shielded_sighash();
    let verify = |bundle: &orchard::pczt::Bundle| {
        assert_eq!(bundle.flag_byte(), if ironwood { 7 } else { 3 });
        bundle.verify_cross_address_restriction().unwrap();
        for action in bundle.actions() {
            action.verify_cv_net().unwrap();
            action
                .output()
                .verify_note_commitment(action.spend())
                .unwrap();
            assert!(action.spend().dummy_sk().is_none());
            if action.spend().spend_auth_sig().is_some() {
                assert_eq!(action.spend().value().unwrap().inner(), 0);
                action.spend().verify_nullifier(None).unwrap();
                action.spend().verify_rk(None).unwrap();
                action
                    .spend()
                    .rk()
                    .verify(&sighash, action.spend().spend_auth_sig().as_ref().unwrap())
                    .unwrap();
            } else {
                action
                    .spend()
                    .verify_nullifier(Some(&viewing_key()))
                    .unwrap();
                action.spend().verify_rk(Some(&viewing_key())).unwrap();
            }
        }
        Ok(())
    };
    if ironwood {
        Verifier::new(original.clone())
            .with_ironwood::<String, _>(verify)
            .unwrap();
    } else {
        Verifier::new(original.clone())
            .with_orchard::<String, _>(verify)
            .unwrap();
    }
}

/// Upstream-standard padding beside positive Sapling input: admitted as an
/// opaque count, with no output row, through both core and native preparation.
fn assert_opaque_padding_admitted(pczt: &Pczt, pool: ReviewPool, count: u32) {
    let admitted = validate(pczt).expect("upstream-standard zero padding is admitted");
    let review = admitted.review();
    assert!(
        review
            .inputs
            .iter()
            .any(|input| input.pool == ReviewPool::Sapling && input.value_zat > 0)
    );
    assert_eq!(
        review
            .opaque_zero_outputs
            .iter()
            .find(|opaque| opaque.pool == pool)
            .map(|opaque| opaque.count),
        Some(count)
    );
    let mut words = [0; 24];
    words[23] = 102;
    let material = VaultDraft::restore_for_network(&words, NetworkId::Testnet)
        .unwrap()
        .complete_restore()
        .unwrap();
    let identity = material.process_viewing_identity().unwrap();
    let (_, child) = request(pczt);
    identity
        .prepare_signing_request(
            SpendPolicy::provisional(NetworkId::Testnet),
            round_request(child),
            limits(),
        )
        .expect("native preparation admits the same padding");
}

#[test]
fn owned_zero_required_input_beside_opaque_output_is_padding() {
    let original = build(Scope::External, true);
    let control = complete_orchard_review(&original);
    let w = wire(&control);
    let index = w["orchard"]["actions"]
        .as_array()
        .unwrap()
        .iter()
        .position(|action| action["spend"]["value"] == 0 && action["output"]["value"] == 0)
        .unwrap();
    assert_pool_commitments_and_inputs(&control, false);
    Verifier::new(control.clone())
        .with_orchard::<String, _>(|bundle| {
            let action = &bundle.actions()[index];
            assert_eq!(action.spend().value().unwrap().inner(), 0);
            assert!(action.spend().spend_auth_sig().is_none());
            assert!(action.spend().dummy_sk().is_none());
            assert_eq!(
                viewing_key().scope_for_address(&action.spend().recipient().unwrap()),
                Some(Scope::External)
            );
            assert!(
                viewing_key()
                    .scope_for_address(&action.output().recipient().unwrap())
                    .is_some()
            );
            assert!(action.output().user_address().is_none());
            Ok(())
        })
        .unwrap();
    let admitted =
        validate(&control).expect("complete zero Required control is a valid ordinary review");
    assert!(
        admitted
            .review()
            .inputs
            .iter()
            .any(|input| input.pool == ReviewPool::Orchard
                && input.action_index == index as u32
                && input.value_zat == 0
                && input.authorization == InputAuthorization::Required)
    );
    let mut w = wire(&control);
    w["orchard"]["actions"][index]["output"]["enc_ciphertext"] =
        json!({"Encrypted": vec![0x42u8; 580]});
    let opaque = parse(w);
    assert_pool_commitments_and_inputs(&opaque, false);
    assert_opaque_padding_admitted(&opaque, ReviewPool::Orchard, 1);
}

#[test]
fn orchard_inflow_is_refused_even_with_opaque_padding() {
    let original = build_scenario(Scope::External, 1, true, viewing_key(), Layout::Inflow);
    let control = complete_orchard_review(&original);
    assert_pool_commitments_and_inputs(&control, false);
    assert_eq!(validate(&control).err().unwrap(), SpendError::OrchardInflow);
    let mut w = wire(&control);
    let actions = w["orchard"]["actions"].as_array_mut().unwrap();
    let input_total: u64 = actions
        .iter()
        .map(|action| action["spend"]["value"].as_u64().unwrap())
        .sum();
    let output_total: u64 = actions
        .iter()
        .map(|action| action["output"]["value"].as_u64().unwrap())
        .sum();
    assert_eq!(output_total - input_total, INPUT / 2);
    let index = actions
        .iter()
        .position(|action| action["spend"]["value"] == 0 && action["output"]["value"] == 0)
        .unwrap();
    actions[index]["output"]["enc_ciphertext"] = json!({"Encrypted": vec![0x42u8; 580]});
    let combined = parse(w);
    assert_pool_commitments_and_inputs(&combined, false);
    assert_eq!(
        validate(&combined).err().unwrap(),
        SpendError::OrchardInflow
    );
    assert_native_prepare_refusal(&combined, SigningRoundPrepareError::OrchardInflow);
}

#[test]
fn nonzero_owned_output_with_valid_commitments_requires_ordinary_memo_review() {
    let original = build(Scope::External, false);
    let control = complete_orchard_review(&original);
    assert_pool_commitments_and_inputs(&control, false);
    validate(&control).expect("nonzero owned output with complete review is valid");
    let mut w = wire(&control);
    let index = w["orchard"]["actions"]
        .as_array()
        .unwrap()
        .iter()
        .position(|action| action["output"]["value"] == INPUT)
        .unwrap();
    w["orchard"]["actions"][index]["output"]["enc_ciphertext"] =
        json!({"Encrypted": vec![0x42u8; 580]});
    let nonzero = parse(w);
    assert_pool_commitments_and_inputs(&nonzero, false);
    assert_refused_before_native_approval(
        nonzero,
        &custom_reason(format!("action {index}: missing memo plaintext")),
    );
}

#[test]
fn opaque_ironwood_zero_with_valid_v3_commitments_and_flags_is_padding() {
    let control = build_scenario(
        Scope::External,
        1,
        true,
        viewing_key(),
        Layout::IronwoodComplete,
    );
    assert_pool_commitments_and_inputs(&control, true);
    let admitted =
        validate(&control).expect("complete owned Ironwood zero-output control is valid");
    assert!(admitted.review().opaque_zero_outputs.is_empty());
    let opaque = build_scenario(
        Scope::External,
        1,
        true,
        viewing_key(),
        Layout::IronwoodOpaque,
    );
    assert_pool_commitments_and_inputs(&opaque, true);
    assert_opaque_padding_admitted(&opaque, ReviewPool::Ironwood, 1);
}
