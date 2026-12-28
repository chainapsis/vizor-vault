//! Host-only regression for completing one retained synthetic producer child at
//! two mathematically valid Orchard commitment-tree checkpoints.
//!
//! These checkpoints are built from the actual retained parent outputs. They
//! are not public-chain anchors, mining evidence, or authority for the Vault to
//! update anchors. This module remains test-only.

use std::{io::Cursor, path::Path};

use incrementalmerkletree::{frontier::CommitmentTree, witness::IncrementalWitness};
use orchard::{
    Anchor,
    note::ExtractedNoteCommitment,
    tree::{MerkleHashOrchard, MerklePath},
};
use pczt::{
    Pczt,
    roles::{
        prover::{OrchardError, Prover},
        redactor::Redactor,
        updater::{AnchorUpdateError, Updater},
    },
};
use sha2::{Digest, Sha256};
use vizor_vault_core::{
    AccountContext,
    spend::{OutputRole, ReviewPool, SpendPolicy, SpendScope, ValidatedSpend},
};
use vizor_vault_protocol::{
    ActionSignature, Message, NetworkId, PoolId, SigningRequest, SigningResponse,
};

use crate::native_producer_finalization::verify_and_finalize_bound_proven_original;

const ROOT: &str = "../../fixtures/approved-schedule-producer/consolidation";
const PUBLIC_SDK_SEED: [u8; 32] = [0; 32];
const VIZOR_OWNER_KEY: &str = "vizor:send-lock-owner-v1";
const PAIRING_SHA256: &str = "78307440a78f02d9eaf4231c9c469f8e6e794acb1cd7a4cdbf2c2fe6182555ff";
const PARENT_ORIGINAL_SHA256: &str =
    "067ca6f70ea6ed43dd8abf41362647664244d473df2cd6f21d15f45f6655eb19";
const PARENT_COMPACT_SHA256: &str =
    "2f750b3c4397d0bc9a0889f6a227ee72196e5e001b9f2094ffbb42f43397f153";
const PARENT_REQUEST_SHA256: &str =
    "fe8f7a787ab100a87a7f5aeedf5e07722f6f1e7a34b522d7a8e0120db8ff86ce";
const CHILD_ORIGINAL_SHA256: &str =
    "7ad63d4f196fffc334ca9fe194bd2d69d77246e66ee7d16b02ecd2d3b139e03e";
const CHILD_COMPACT_SHA256: &str =
    "638dc53e2040f91ce0e00a844903bd172dd40a3957b87d9ed4fecec4f5c1b347";
const CHILD_REQUEST_SHA256: &str =
    "c6e011141310383c26c9bdfcf3fad4d831f60710a7bfc0afcbfa911f2a75aac3";
const FROZEN_EFFECT: [u8; 32] = [
    0xba, 0x09, 0x8c, 0x30, 0x34, 0xeb, 0x1d, 0x66, 0x75, 0xb1, 0xec, 0xc7, 0x5e, 0xf4, 0xa2, 0x3b,
    0x49, 0x12, 0x0e, 0xa6, 0x88, 0x22, 0x29, 0x42, 0x7a, 0xf0, 0x19, 0xc8, 0xcf, 0xe5, 0xd1, 0xc8,
];

struct LoadedNode {
    original: Vec<u8>,
    request: SigningRequest,
    validated: ValidatedSpend,
}

#[derive(Clone)]
struct SyntheticCheckpoints {
    matched_action: usize,
    input_action: usize,
    nullifier: [u8; 32],
    anchor_a: Anchor,
    witness_a: MerklePath,
    anchor_b: Anchor,
    witness_b: MerklePath,
    wrong_witness_b: MerklePath,
}

#[derive(Debug, PartialEq, Eq)]
enum AssignmentError {
    MissingNullifier,
    DuplicateNullifier,
    SignatureCoordinate,
    Anchor(AnchorUpdateError),
    Witness(String),
}

fn fixture_path(relative: &str) -> std::path::PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join(ROOT)
        .join(relative)
}

fn read_bound(relative: &str, sha256: &str) -> Vec<u8> {
    let bytes = std::fs::read(fixture_path(relative)).unwrap();
    assert_eq!(hex::encode(Sha256::digest(&bytes)), sha256, "{relative}");
    bytes
}

// Check canonical encoding on the current wire after verifying the complete
// retained source against its capture hash and pinned domain bindings.
fn canonical_message(bytes: &[u8], message_kind: vizor_vault_protocol::MessageKind) -> Message {
    let message = Message::decode_for_kind(message_kind, bytes).unwrap();
    assert_eq!(message.encode().unwrap(), bytes);
    message
}

fn load_nodes() -> (AccountContext, LoadedNode, LoadedNode) {
    let Message::AccountExport(pairing) = canonical_message(
        &crate::current_account::encoded(&read_bound("account-export.pb", PAIRING_SHA256)),
        vizor_vault_protocol::MessageKind::Account,
    ) else {
        panic!("retained account is not an account export")
    };
    let canonical =
        crate::round_fixture::account_from_seed(NetworkId::Testnet, &PUBLIC_SDK_SEED).unwrap();
    assert_eq!(pairing, canonical);
    assert_eq!(pairing.seed_fingerprint, canonical.seed_fingerprint);
    let account =
        vizor_vault_store::synthetic_account::account_context(NetworkId::Testnet, &[0; 32])
            .unwrap();
    assert_eq!(account.network(), NetworkId::Testnet);

    let parent = load_node(
        &account,
        "nodes/001",
        PARENT_ORIGINAL_SHA256,
        PARENT_COMPACT_SHA256,
        PARENT_REQUEST_SHA256,
    );
    let child = load_node(
        &account,
        "nodes/002",
        CHILD_ORIGINAL_SHA256,
        CHILD_COMPACT_SHA256,
        CHILD_REQUEST_SHA256,
    );
    (account, parent, child)
}

fn load_node(
    account: &AccountContext,
    root: &str,
    original_sha256: &str,
    compact_sha256: &str,
    request_sha256: &str,
) -> LoadedNode {
    let original = read_bound(&format!("{root}/original.pczt"), original_sha256);
    let compact = read_bound(&format!("{root}/compact.pczt"), compact_sha256);
    let captured = read_bound(&format!("{root}/single-request.pb"), request_sha256);
    let current = crate::round_fixture::retained_public_request(&captured);
    let Message::SigningRoundRequest(round) = canonical_message(
        &current.encode().unwrap(),
        vizor_vault_protocol::MessageKind::RoundRequest,
    ) else {
        panic!("retained request is not a sign-request")
    };
    assert_eq!(round.children().len(), 1);
    let request = round.children()[0].request();
    assert_eq!(request.pczt(), compact);
    assert_eq!(request.account_commitment, account.account_commitment());
    let request = request.clone();
    let validated = vizor_vault_core::signing_account::SigningAccountContext::from_account_export(
        &crate::round_fixture::account_from_seed(NetworkId::Testnet, &PUBLIC_SDK_SEED).unwrap(),
    )
    .unwrap()
    .validate_member(
        SpendPolicy::provisional(NetworkId::Testnet),
        &request,
        SpendScope::Single,
    )
    .unwrap();
    LoadedNode {
        original,
        request,
        validated,
    }
}

fn decoded_cmx(bytes: &[u8; 32]) -> ExtractedNoteCommitment {
    Option::from(ExtractedNoteCommitment::from_bytes(bytes))
        .expect("validator-produced Orchard CMX is canonical")
}

fn cmx_leaf(bytes: &[u8; 32]) -> MerkleHashOrchard {
    MerkleHashOrchard::from_cmx(&decoded_cmx(bytes))
}

fn synthetic_checkpoints(parent: &ValidatedSpend, child: &ValidatedSpend) -> SyntheticCheckpoints {
    let positive_inputs = child
        .verified_facts()
        .shielded_inputs()
        .iter()
        .filter(|input| input.pool() == ReviewPool::Orchard && input.value_zat() > 0)
        .collect::<Vec<_>>();
    assert_eq!(positive_inputs.len(), 1);
    let input = positive_inputs[0];
    let mut outputs = parent
        .verified_facts()
        .shielded_outputs()
        .iter()
        .filter(|output| output.pool() == ReviewPool::Orchard)
        .collect::<Vec<_>>();
    outputs.sort_by_key(|output| output.action_index());
    assert!(!outputs.is_empty());
    assert!(
        outputs
            .windows(2)
            .all(|pair| pair[0].action_index() < pair[1].action_index())
    );

    let matches = outputs
        .iter()
        .filter(|output| {
            output.note_commitment() == input.note_commitment()
                && output.value_zat() == input.value_zat()
                && output.receiver() == Some(input.recipient())
                && matches!(
                    output.role(),
                    Some(OutputRole::OwnedExternalPayment | OutputRole::OwnedInternal)
                )
        })
        .collect::<Vec<_>>();
    assert_eq!(matches.len(), 1);
    let matched_action = matches[0].action_index() as usize;
    assert_eq!(matched_action, 8);
    assert_eq!(input.action_index(), 1);

    let mut tree = CommitmentTree::<MerkleHashOrchard, 32>::empty();
    let mut witnesses = Vec::<IncrementalWitness<MerkleHashOrchard, 32>>::new();
    let mut checkpoint_a = None;
    for output in outputs {
        let leaf = cmx_leaf(output.note_commitment());
        for witness in &mut witnesses {
            witness
                .append(leaf)
                .expect("synthetic parent tree has capacity");
        }
        tree.append(leaf)
            .expect("synthetic parent tree has capacity");
        witnesses.push(IncrementalWitness::from_tree(tree.clone()).unwrap());
        if output.action_index() as usize == matched_action {
            let witness = witnesses.last().unwrap();
            checkpoint_a = Some((
                Anchor::from(witness.root()),
                MerklePath::from(witness.path().unwrap()),
            ));
        }
    }
    let (anchor_a, witness_a) = checkpoint_a.unwrap();
    let anchor_b = Anchor::from(witnesses[matched_action].root());
    let witness_b = MerklePath::from(witnesses[matched_action].path().unwrap());
    let wrong_index = if matched_action == 0 { 1 } else { 0 };
    let wrong_witness_b = MerklePath::from(witnesses[wrong_index].path().unwrap());
    assert_ne!(anchor_a.to_bytes(), anchor_b.to_bytes());
    assert_eq!(
        witness_a.root(decoded_cmx(input.note_commitment())),
        anchor_a
    );
    assert_eq!(
        witness_b.root(decoded_cmx(input.note_commitment())),
        anchor_b
    );
    assert_ne!(wrong_witness_b.position(), witness_b.position());

    SyntheticCheckpoints {
        matched_action,
        input_action: input.action_index() as usize,
        nullifier: *input.nullifier(),
        anchor_a,
        witness_a,
        anchor_b,
        witness_b,
        wrong_witness_b,
    }
}

fn complete_by_nullifier(
    original: &[u8],
    expected_action: usize,
    nullifier: [u8; 32],
    anchor: Anchor,
    witness: MerklePath,
) -> Result<Pczt, AssignmentError> {
    let parsed =
        Pczt::parse(original).map_err(|error| AssignmentError::Witness(format!("{error:?}")))?;
    let action = select_action_by_nullifier(
        parsed
            .orchard()
            .actions()
            .iter()
            .enumerate()
            .map(|(index, action)| (index, *action.spend().nullifier())),
        nullifier,
    )?;
    if action != expected_action {
        return Err(AssignmentError::SignatureCoordinate);
    }
    let cleared = Redactor::new(parsed)
        .redact_orchard_with(|mut orchard| {
            orchard.clear_anchor();
            orchard.redact_action(action, |mut target| target.clear_spend_witness());
        })
        .finish();
    let updated = Updater::new(cleared)
        .set_orchard_anchor(anchor)
        .map_err(AssignmentError::Anchor)?
        .set_orchard_spend_witnesses([(action, witness)])
        .map_err(|error| AssignmentError::Witness(format!("{error:?}")))?;
    Ok(updated.finish())
}

fn select_action_by_nullifier(
    actions: impl IntoIterator<Item = (usize, [u8; 32])>,
    expected: [u8; 32],
) -> Result<usize, AssignmentError> {
    let mut matches = actions
        .into_iter()
        .filter(|(_, nullifier)| *nullifier == expected)
        .map(|(index, _)| index);
    let first = matches.next().ok_or(AssignmentError::MissingNullifier)?;
    if matches.next().is_some() {
        return Err(AssignmentError::DuplicateNullifier);
    }
    Ok(first)
}

fn normalized_without_anchor_and_owned_witness(pczt: Pczt, action: usize) -> Vec<u8> {
    Redactor::new(pczt)
        .redact_orchard_with(|mut orchard| {
            orchard.clear_anchor();
            orchard.redact_action(action, |mut target| target.clear_spend_witness());
        })
        .finish()
        .serialize()
        .unwrap()
}

fn sign_child(child: LoadedNode) -> SigningResponse {
    assert_eq!(*child.validated.effect_hash(), FROZEN_EFFECT);
    assert_eq!(*child.validated.shielded_sighash(), FROZEN_EFFECT);
    assert_eq!(child.validated.review().fee_zat, 15_000);
    assert!(
        child.validated.review().outputs.iter().any(|output| {
            output.pool == ReviewPool::Ironwood && output.amount_zat == 1_000_000
        })
    );
    let review_hash = *child.validated.review_hash();
    // Online-only synthetic signing with the upstream PCZT signer; no core
    // approval or native authorization surface is exported for a raw seed.
    let key =
        orchard::keys::SpendingKey::from_zip32_seed(&PUBLIC_SDK_SEED, 1, zip32::AccountId::ZERO)
            .unwrap();
    let ask = orchard::keys::SpendAuthorizingKey::from(&key);
    let mut signer =
        pczt::roles::signer::Signer::new(Pczt::parse(child.request.pczt()).unwrap()).unwrap();
    for location in child.validated.required_signatures() {
        match location.pool {
            ReviewPool::Orchard => signer
                .sign_orchard(location.action_index as usize, &ask)
                .unwrap(),
            ReviewPool::Ironwood => signer
                .sign_ironwood(location.action_index as usize, &ask)
                .unwrap(),
            _ => panic!("shielded synthetic child"),
        }
    }
    let signed = signer.finish();
    let signatures = child
        .validated
        .required_signatures()
        .iter()
        .map(|location| {
            let actions = match location.pool {
                ReviewPool::Orchard => signed.orchard().actions(),
                ReviewPool::Ironwood => signed.ironwood().actions(),
                _ => unreachable!(),
            };
            ActionSignature {
                pool: match location.pool {
                    ReviewPool::Orchard => PoolId::Orchard,
                    ReviewPool::Ironwood => PoolId::Ironwood,
                    _ => unreachable!(),
                },
                action_index: location.action_index,
                signature: actions[location.action_index as usize]
                    .spend()
                    .spend_auth_sig()
                    .unwrap()
                    .into(),
            }
        })
        .collect();
    let response = SigningResponse::new(
        child.request.request_id,
        child.request.account_commitment,
        child.request.request_digest,
        review_hash,
        signatures,
    )
    .unwrap();
    response
        .verify_binding(&child.request, review_hash)
        .unwrap();
    assert_eq!(response.signatures.len(), 1);
    assert_eq!(response.signatures[0].pool, PoolId::Orchard);
    assert_eq!(response.signatures[0].action_index, 1);
    response
}

fn prove(original: Pczt) -> Pczt {
    Prover::new(original)
        .create_orchard_proof(super::native_immediate_corpus::post_nu6_3_proving_key())
        .unwrap()
        .create_ironwood_proof(super::native_immediate_corpus::post_nu6_3_proving_key())
        .unwrap()
        .finish()
}

fn transaction_auth_commitment(bytes: &[u8]) -> [u8; 32] {
    let mut cursor = Cursor::new(bytes);
    let transaction = zcash_primitives::transaction::Transaction::read(
        &mut cursor,
        zcash_protocol::consensus::BranchId::Nu6_3,
    )
    .unwrap();
    assert_eq!(cursor.position(), bytes.len() as u64);
    transaction.auth_commitment().as_bytes().try_into().unwrap()
}

fn finalize_variant(
    label: &str,
    anchored: Pczt,
    signatures: &[ActionSignature],
) -> crate::native_producer_finalization::FinalizedProvenTransaction {
    // The shared online finalizer requires its host custody marker. Install it
    // only after the anchor-only normalization assertions above, and keep it
    // identical in the retained and proven copies.
    let retained = Updater::new(anchored)
        .update_global_with(|mut global| {
            global.set_proprietary(VIZOR_OWNER_KEY.to_owned(), vec![1]);
        })
        .finish();
    let proven = prove(retained.clone()).serialize().unwrap();
    let retained = retained.serialize().unwrap();
    let finalized =
        verify_and_finalize_bound_proven_original(&retained, &proven, signatures, FROZEN_EFFECT)
            .unwrap();
    if let Some(root) = std::env::var_os("VAULT_ANCHOR_ARTIFACT_DIR") {
        let root = std::path::PathBuf::from(root);
        std::fs::create_dir_all(&root).unwrap();
        std::fs::write(
            root.join(format!("{label}-anchored-unproven.pczt")),
            retained,
        )
        .unwrap();
        std::fs::write(root.join(format!("{label}-proven.pczt")), proven).unwrap();
        std::fs::write(
            root.join(format!("{label}-transaction.bin")),
            &finalized.bytes,
        )
        .unwrap();
    }
    finalized
}

#[test]
fn actual_consolidation_child_reuses_pre_anchor_signature_across_two_valid_anchors() {
    let (_account, parent, child) = load_nodes();
    let checkpoints = synthetic_checkpoints(&parent.validated, &child.validated);
    let response = sign_child(child);
    if let Some(root) = std::env::var_os("VAULT_ANCHOR_ARTIFACT_DIR") {
        let root = std::path::PathBuf::from(root);
        std::fs::create_dir_all(&root).unwrap();
        std::fs::write(
            root.join("pre-collected-signatures.json"),
            serde_json::to_vec(&response.signatures.iter().map(|s| serde_json::json!({"pool":s.pool as u8,"index":s.action_index,"signature":hex::encode(&s.signature)})).collect::<Vec<_>>()).unwrap(),
        )
        .unwrap();
    }
    let historical = Pczt::parse(&read_bound(
        "nodes/002/original.pczt",
        CHILD_ORIGINAL_SHA256,
    ))
    .unwrap();
    let normalized =
        normalized_without_anchor_and_owned_witness(historical, checkpoints.input_action);

    let variant_a = complete_by_nullifier(
        &read_bound("nodes/002/original.pczt", CHILD_ORIGINAL_SHA256),
        checkpoints.input_action,
        checkpoints.nullifier,
        checkpoints.anchor_a,
        checkpoints.witness_a.clone(),
    )
    .unwrap();
    let variant_b = complete_by_nullifier(
        &read_bound("nodes/002/original.pczt", CHILD_ORIGINAL_SHA256),
        checkpoints.input_action,
        checkpoints.nullifier,
        checkpoints.anchor_b,
        checkpoints.witness_b.clone(),
    )
    .unwrap();
    assert_eq!(
        normalized_without_anchor_and_owned_witness(variant_a.clone(), checkpoints.input_action),
        normalized
    );
    assert_eq!(
        normalized_without_anchor_and_owned_witness(variant_b.clone(), checkpoints.input_action),
        normalized
    );

    let finalized_a = finalize_variant("checkpoint-a", variant_a, &response.signatures);
    let finalized_b = finalize_variant("checkpoint-b", variant_b, &response.signatures);
    assert_eq!(finalized_a.txid, FROZEN_EFFECT);
    assert_eq!(finalized_b.txid, FROZEN_EFFECT);
    assert_eq!(finalized_a.effect_hash, FROZEN_EFFECT);
    assert_eq!(finalized_b.effect_hash, FROZEN_EFFECT);
    assert_eq!(finalized_a.signature_count, 1);
    assert_eq!(finalized_b.signature_count, 1);
    assert_ne!(
        transaction_auth_commitment(&finalized_a.bytes),
        transaction_auth_commitment(&finalized_b.bytes)
    );
    assert_ne!(finalized_a.bytes, finalized_b.bytes);
    // Proof generation is randomized. The differing authorization bytes are not
    // attributed solely to the two synthetic anchor checkpoints.
}

#[test]
fn actual_consolidation_child_rejects_wrong_parent_witness() {
    let (_account, parent, child) = load_nodes();
    let checkpoints = synthetic_checkpoints(&parent.validated, &child.validated);
    let wrong = complete_by_nullifier(
        &child.original,
        checkpoints.input_action,
        checkpoints.nullifier,
        checkpoints.anchor_b,
        checkpoints.wrong_witness_b,
    )
    .unwrap();
    let error = match Prover::new(wrong)
        .create_orchard_proof(super::native_immediate_corpus::post_nu6_3_proving_key())
    {
        Ok(_) => panic!("wrong actual witness unexpectedly proved"),
        Err(error) => error,
    };
    assert!(matches!(error, OrchardError::InconsistentWitness(_)));
}

#[test]
fn v5_actual_fixture_rejects_post_signature_anchor_update() {
    const V5: &[u8] =
        include_bytes!("../../../fixtures/producer-contract/v5-orchard-to-sapling/base.pczt");
    assert_eq!(
        hex::encode(Sha256::digest(V5)),
        "5d822dcc6a6e757282ba8feb864e854a06ea75e25c6de07abfa92ee97d4cada3"
    );
    let parsed = Pczt::parse(V5).unwrap();
    let cleared = Redactor::new(parsed)
        .redact_orchard_with(|mut orchard| orchard.clear_anchor())
        .finish();
    let (_account, parent, child) = load_nodes();
    let anchor = synthetic_checkpoints(&parent.validated, &child.validated).anchor_a;
    assert!(matches!(
        Updater::new(cleared).set_orchard_anchor(anchor),
        Err(AnchorUpdateError::UnsupportedTransactionFormat)
    ));
}

#[test]
fn actual_request_shape_and_nullifier_assignment_substitutions_fail_closed() {
    let (_account, parent, child) = load_nodes();
    let checkpoints = synthetic_checkpoints(&parent.validated, &child.validated);
    let response = sign_child(child);

    let alternate = SigningRequest::new(
        response.request_id,
        parent.request.network,
        parent.request.account_commitment,
        parent.request.pczt().to_vec(),
    )
    .unwrap();
    assert_eq!(alternate.request_id, response.request_id);
    assert_eq!(alternate.account_commitment, response.account_commitment);
    assert_ne!(alternate.request_digest, response.request_digest);
    assert!(
        response
            .verify_binding(&alternate, response.review_hash)
            .is_err()
    );
    assert!(Pczt::parse(&parent.original).is_ok());
    assert_ne!(parent.validated.effect_hash(), &FROZEN_EFFECT);
    assert_eq!(parent.validated.required_signatures().len(), 3);
    assert_ne!(
        parent.validated.required_signatures(),
        response
            .signatures
            .iter()
            .map(|signature| vizor_vault_core::spend::SignatureLocation {
                pool: match signature.pool {
                    PoolId::Orchard => ReviewPool::Orchard,
                    PoolId::Ironwood => ReviewPool::Ironwood,
                    PoolId::Transparent => ReviewPool::Transparent,
                    PoolId::Sapling => ReviewPool::Sapling,
                    PoolId::QuantumSafe => ReviewPool::QuantumSafe,
                },
                action_index: signature.action_index,
            })
            .collect::<Vec<_>>()
    );

    let mut missing = checkpoints.nullifier;
    missing[0] ^= 1;
    assert_eq!(
        complete_by_nullifier(
            &read_bound("nodes/002/original.pczt", CHILD_ORIGINAL_SHA256),
            checkpoints.input_action,
            missing,
            checkpoints.anchor_a,
            checkpoints.witness_a.clone(),
        )
        .unwrap_err(),
        AssignmentError::MissingNullifier
    );
    assert_eq!(
        complete_by_nullifier(
            &read_bound("nodes/002/original.pczt", CHILD_ORIGINAL_SHA256),
            checkpoints.input_action + 1,
            checkpoints.nullifier,
            checkpoints.anchor_a,
            checkpoints.witness_a,
        )
        .unwrap_err(),
        AssignmentError::SignatureCoordinate
    );
    assert_eq!(
        select_action_by_nullifier(
            [(0, checkpoints.nullifier), (2, checkpoints.nullifier)],
            checkpoints.nullifier,
        ),
        Err(AssignmentError::DuplicateNullifier)
    );
    assert_eq!(checkpoints.matched_action, 8);
}
