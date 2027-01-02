//! Standalone WASM engine for the Vizor Vault companion demo (Phase 2).
//!
//! Builds real synthetic Mainnet and Testnet Orchard/Ironwood and Quantum-Safe (Bonsai v7)
//! PCZT signing requests bound to ANY arbitrary scanned Vault `vv-account` QR,
//! and performs real cryptographic RedPallas & Bonsai signature verification
//! on signed `vv-round-response` QRs returned by Vizor Vault.

use std::collections::BTreeSet;
use std::convert::Infallible;

use incrementalmerkletree::Retention;
use orchard::{
    keys::{FullViewingKey, Scope, SpendingKey},
    tree::MerkleHashOrchard,
};
use pczt::roles::{
    creator::Creator,
    io_finalizer::IoFinalizer,
    signer::{Signer, SpendAuthSignature},
    updater::Updater,
};
use rand::{SeedableRng, rngs::StdRng};
use serde::Serialize;
use sha2::{Digest as _, Sha256};
use shardtree::{ShardTree, store::memory::MemoryShardStore};
use transparent::{
    bundle::OutPoint,
    keys::{NonHardenedChildIndex, TransparentKeyScope},
    pq::{ParameterSet, single_key},
};
use vizor_vault_protocol::{
    AccountExport, Message, MessageKind, NetworkId, PoolId, QrReassembler, ReceiveStatus,
    RequestId, SigningRequest,
    logical_manifest::LogicalOperationId,
    pq_keys::PQ_PUBLIC_KEY_BYTES,
    signing_round::{SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse},
};
use wasm_bindgen::prelude::*;
use zakura_pq_keys::{PqKeyPolicy, PqKeyScope};
use zcash_keys::keys::UnifiedFullViewingKey;
use zcash_primitives::transaction::{
    builder::{BuildConfig, Builder, BundlePadding},
    fees::zip317::FeeRule,
    pq::pczt::KeyOrigin,
    v7::PqTxOut,
};
use zcash_protocol::{
    consensus::{BlockHeight, Network, NetworkConstants, NetworkUpgrade, Parameters},
    memo::MemoBytes,
    value::Zatoshis,
};

mod nu9;
pub use nu9::{
    BuiltHwksOutput, build_key_upgrade_request, build_nu9_payment_request, derive_hybrid_address,
    verify_hwks_response,
};

const SYNTHETIC_RECIPIENT_SEED: [u8; 32] = [0x61; 32];
const SYNTHETIC_PQ_RECIPIENT_KEY: [u8; 40] = [0x73; 40];

fn schedule(network: NetworkId) -> Network {
    match network {
        NetworkId::Mainnet => Network::MainNetwork,
        NetworkId::Testnet => Network::TestNetwork,
    }
}

fn activation(params: Network, upgrade: NetworkUpgrade) -> Result<BlockHeight, String> {
    params
        .activation_height(upgrade)
        .ok_or_else(|| format!("Missing activation for {upgrade:?}"))
}

fn orchard_ua(params: Network, address: orchard::Address) -> Result<String, String> {
    use zcash_address::unified::{Address, Encoding, Receiver, Revision, Uitem};
    Address::try_from_items(
        Revision::R0,
        vec![Uitem::Data(Receiver::Orchard(
            address.to_raw_address_bytes(),
        ))],
    )
    .map(|ua| ua.encode(&params.network_type()))
    .map_err(|e| format!("Invalid Orchard receiver: {e:?}"))
}

#[wasm_bindgen]
pub fn derive_unified_address_from_account(input: &[u8]) -> Result<String, String> {
    let account = decode_account(input)?;
    let params = schedule(account.network);
    let fvk = decode_fvk(&account, params)?;
    orchard_ua(params, fvk.address_at(0u32, Scope::External))
}

fn verify_account_pq_binding(account: &AccountExport) -> Result<(), String> {
    if account.pq_keys.is_none() && account.shielded_pq_keys.is_none() {
        return Ok(());
    }
    let params = schedule(account.network);
    let ufvk = UnifiedFullViewingKey::decode(&params, &account.canonical_ufvk)
        .map_err(|e| format!("Invalid UFVK for Quantum-Safe PQ binding: {e}"))?;
    let transparent_account = ufvk.p2pkh().ok_or_else(|| {
        "Account UFVK lacks transparent key required to verify Quantum-Safe PQ binding".to_string()
    })?;
    let pubkey = transparent_account
        .derive_address_pubkey(TransparentKeyScope::EXTERNAL, NonHardenedChildIndex::ZERO)
        .map_err(|_| {
            "Failed to derive transparent external child 0/0 pubkey for PQ binding".to_string()
        })?;
    if let Some(shielded) = &account.shielded_pq_keys {
        let digest =
            shielded.binding_digest(&account.account_commitment, &account.seed_fingerprint);
        let signature = secp256k1::ecdsa::Signature::from_compact(&shielded.binding_signature)
            .map_err(|_| "Invalid shielded PQ signature encoding".to_string())?;
        secp256k1::ecdsa::verify(&signature, secp256k1::Message::from_digest(digest), &pubkey)
            .map_err(|_| "Invalid shielded PQ key binding".to_string())?;
    }
    let Some(keys) = account.pq_keys.as_ref() else {
        return Ok(());
    };
    let sig_bytes = keys
        .binding_signature()
        .ok_or_else(|| "Missing Quantum-Safe PQ binding signature".to_string())?;
    let signature = secp256k1::ecdsa::Signature::from_compact(sig_bytes)
        .map_err(|_| "Invalid Quantum-Safe PQ binding signature encoding".to_string())?;
    let digest = keys
        .binding_digest(&account.account_commitment)
        .map_err(|e| format!("Failed to compute Quantum-Safe PQ binding digest: {e:?}"))?;
    secp256k1::ecdsa::verify(&signature, secp256k1::Message::from_digest(digest), &pubkey)
        .map_err(|_| "Quantum-Safe PQ key binding signature verification failed".to_string())?;
    Ok(())
}

fn decode_account(input: &[u8]) -> Result<AccountExport, String> {
    let acct = if input.starts_with(&[8, 1, 16, MessageKind::Account as u8]) {
        let mut rx = QrReassembler::new_untimed();
        match rx.receive(input, std::time::Duration::ZERO) {
            Ok(ReceiveStatus::Complete(Message::AccountExport(acct))) => acct,
            Ok(_) => return Err("Expected single-part Account QR frame".into()),
            Err(e) => return Err(format!("Invalid Account QR frame: {e:?}")),
        }
    } else {
        match Message::decode_for_kind(MessageKind::Account, input) {
            Ok(Message::AccountExport(acct)) => acct,
            Ok(_) => return Err("Decoded message is not Account".into()),
            Err(e) => return Err(format!("Invalid Account Protobuf: {e:?}")),
        }
    };
    verify_account_pq_binding(&acct)?;
    Ok(acct)
}

fn decode_fvk(account: &AccountExport, params: Network) -> Result<FullViewingKey, String> {
    let ufvk = UnifiedFullViewingKey::decode(&params, &account.canonical_ufvk)
        .map_err(|e| format!("Failed to decode UFVK: {e}"))?;
    ufvk.orchard()
        .cloned()
        .ok_or_else(|| "Account UFVK does not contain an Orchard/Ironwood viewing key".into())
}

fn synthetic_funding_note(
    fvk: &FullViewingKey,
    note_zat: u64,
    seed_tag: &[u8],
    target: BlockHeight,
) -> Result<(orchard::Anchor, orchard::Note, orchard::tree::MerklePath), String> {
    let mut tree =
        ShardTree::<_, 32, 16>::new(MemoryShardStore::<MerkleHashOrchard, u32>::empty(), 100);
    let address = fvk.address_at(0u32, Scope::External);
    let value = orchard::value::NoteValue::from_raw(note_zat);

    // Derive a valid canonical Rho (Pallas base field element) deterministically from seed_tag.
    let mut counter = 0u32;
    let rho = loop {
        let mut h = Sha256::new();
        h.update(seed_tag);
        h.update(counter.to_le_bytes());
        let candidate: [u8; 32] = h.finalize().into();
        if let Some(rho) =
            Option::<orchard::note::Rho>::from(orchard::note::Rho::from_bytes(&candidate))
        {
            break rho;
        }
        counter = counter.wrapping_add(1);
    };
    let rseed_bytes: [u8; 32] = {
        let mut h = Sha256::new();
        h.update(b"vizor-demo-wasm-rseed:");
        h.update(seed_tag);
        h.finalize().into()
    };
    let rseed = orchard::note::RandomSeed::from_bytes(rseed_bytes, &rho)
        .into_option()
        .ok_or_else(|| "failed to derive synthetic RandomSeed".to_string())?;
    let note =
        orchard::Note::from_parts(address, value, rho, rseed, orchard::note::NoteVersion::V3)
            .into_option()
            .ok_or_else(|| "failed to construct synthetic Ironwood note".to_string())?;

    let cmx: orchard::note::ExtractedNoteCommitment = note.commitment().into();
    tree.append(MerkleHashOrchard::from_cmx(&cmx), Retention::Marked)
        .map_err(|e| format!("tree append: {e:?}"))?;
    tree.checkpoint(u32::from(target) - 1)
        .map_err(|e| format!("tree checkpoint: {e:?}"))?;
    let path = tree
        .witness_at_checkpoint_depth(0u64.into(), 0)
        .map_err(|e| format!("tree witness: {e:?}"))?
        .ok_or_else(|| "missing witness".to_string())?;
    let anchor: orchard::Anchor = path.root(MerkleHashOrchard::from_cmx(&cmx)).into();
    Ok((anchor, note, path.into()))
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BuiltRequestOutput {
    pub request_protobuf_hex: String,
    pub round_digest_hex: String,
    pub pczt_hex: String,
    pub recipient_address: String,
    pub fee_zat: u64,
    pub input_zat: u64,
    pub change_zat: u64,
    pub pool: &'static str,
    pub pq_public_key_hex: Option<String>,
}

/// Core Rust builder for a real synthetic Ironwood/Orchard signing request bound to ANY UFVK.
pub fn build_orchard_request(
    account_input: &[u8],
    amount_zat: u64,
    memo_text: &str,
    wrong_network: bool,
) -> Result<BuiltRequestOutput, String> {
    if amount_zat == 0 {
        return Err("Amount must be greater than 0 zatoshis".into());
    }
    if amount_zat > vizor_vault_protocol::signing_limits::MAX_MONEY {
        return Err("Amount exceeds Zcash maximum supply (21,000,000 ZEC)".into());
    }
    let account = decode_account(account_input)?;
    let target_network = if wrong_network {
        match account.network {
            NetworkId::Mainnet => NetworkId::Testnet,
            NetworkId::Testnet => NetworkId::Mainnet,
        }
    } else {
        account.network
    };
    let account_params = schedule(account.network);
    let target_params = schedule(target_network);
    let fvk = decode_fvk(&account, account_params)?;

    let recipient_fvk = FullViewingKey::from(
        &SpendingKey::from_zip32_seed(
            &SYNTHETIC_RECIPIENT_SEED,
            target_params.network_type().coin_type(),
            zip32::AccountId::ZERO,
        )
        .map_err(|_| "failed to derive synthetic recipient FVK".to_string())?,
    );
    let recipient_addr = recipient_fvk.address_at(1000u32, Scope::External);
    let recipient_ua = orchard_ua(target_params, recipient_addr)?;
    let target = activation(target_params, NetworkUpgrade::Nu7)?;

    let memo_bytes = if memo_text.trim().is_empty() {
        MemoBytes::empty()
    } else {
        MemoBytes::from_bytes(memo_text.trim().as_bytes())
            .map_err(|e| format!("Invalid memo (max 512 bytes): {e:?}"))?
    };

    // Fund a synthetic note with generous headroom over payment + ZIP-317 fee.
    let input_zat = amount_zat.saturating_add(500_000);
    let mut seed_tag = b"vizor-demo-wasm-note:".to_vec();
    seed_tag.extend_from_slice(account.account_commitment.as_bytes());
    seed_tag.extend_from_slice(&amount_zat.to_le_bytes());
    let (anchor, note, path) = synthetic_funding_note(&fvk, input_zat, &seed_tag, target)?;

    let make_builder = |change_val: u64| -> Result<Builder<Network, ()>, String> {
        let mut builder = Builder::new(
            target_params,
            target,
            BuildConfig::Standard {
                sapling_anchor: None,
                orchard_anchor: None,
                ironwood_anchor: Some(anchor),
                orchard_padding: BundlePadding::DEFAULT,
                ironwood_padding: BundlePadding::DEFAULT,
            },
        );
        builder
            .add_ironwood_spend::<Infallible>(fvk.clone(), note, path.clone())
            .map_err(|e| format!("add Ironwood spend: {e:?}"))?;
        builder
            .add_ironwood_output::<Infallible>(
                Some(fvk.to_ovk(Scope::External)),
                recipient_addr,
                Zatoshis::from_u64(amount_zat).map_err(|e| format!("amount: {e:?}"))?,
                memo_bytes.clone(),
            )
            .map_err(|e| format!("add Ironwood output: {e:?}"))?;
        builder
            .add_ironwood_output::<Infallible>(
                Some(fvk.to_ovk(Scope::Internal)),
                fvk.address_at(0u32, Scope::Internal),
                Zatoshis::from_u64(change_val).map_err(|e| format!("change: {e:?}"))?,
                MemoBytes::empty(),
            )
            .map_err(|e| format!("add Ironwood change: {e:?}"))?;
        Ok(builder)
    };

    let rule = FeeRule::standard();
    let fee_zat = make_builder(0)?
        .get_fee(&rule)
        .map_err(|e| format!("fee calculation: {e:?}"))?
        .into_u64();
    let change_zat = input_zat
        .checked_sub(amount_zat.saturating_add(fee_zat))
        .ok_or_else(|| "synthetic input insufficient for amount + fee".to_string())?;

    let rng_seed: [u8; 32] = {
        let mut h = Sha256::new();
        h.update(b"vizor-demo-wasm-pczt:");
        h.update(account.account_commitment.as_bytes());
        h.update(amount_zat.to_le_bytes());
        h.update(memo_text.as_bytes());
        h.finalize().into()
    };
    let built = make_builder(change_zat)?
        .build_for_pczt(StdRng::from_seed(rng_seed), &rule)
        .map_err(|e| format!("build PCZT: {e:?}"))?;
    let recipient_action_idx = built
        .ironwood_meta
        .output_action_index(0)
        .ok_or_else(|| "missing recipient action index".to_string())?;

    let created = Creator::build_from_parts(built.pczt_parts)
        .ok_or_else(|| "failed to create PCZT from parts".to_string())?;
    let updated = Updater::new(created)
        .update_ironwood_with(|mut bundle| {
            bundle.update_action_with(recipient_action_idx, |mut action| {
                action.set_output_user_address(recipient_ua.clone());
                Ok(())
            })?;
            Ok(())
        })
        .map_err(|e| format!("attach recipient address: {e:?}"))?
        .finish();
    let finalized = IoFinalizer::new(updated)
        .finalize_io()
        .map_err(|e| format!("finalize IO: {e:?}"))?;

    // Attach ZIP-32 spend derivation using the scanned account's seed_fingerprint.
    let coin_type = target_params.network_type().coin_type();
    let zip32_path = vec![
        32 | (1 << 31),
        coin_type | (1 << 31),
        account.account_index | (1 << 31),
    ];
    let with_deriv = Updater::new(finalized)
        .update_ironwood_with(|mut bundle| {
            let unsigned: Vec<usize> = bundle
                .bundle()
                .actions()
                .iter()
                .enumerate()
                .filter_map(|(idx, a)| a.spend().spend_auth_sig().is_none().then_some(idx))
                .collect();
            for idx in unsigned {
                bundle.update_action_with(idx, |mut action| {
                    action.set_spend_zip32_derivation(
                        orchard::pczt::Zip32Derivation::parse(
                            *account.seed_fingerprint.as_bytes(),
                            zip32_path.clone(),
                        )
                        .expect("hardened zip32 path"),
                    );
                    Ok(())
                })?;
            }
            Ok(())
        })
        .map_err(|e| format!("attach spend derivation: {e:?}"))?
        .finish();

    // Vault requires the recoverable memo plaintext for every reviewed output.
    let pczt_bytes = pczt::roles::redactor::Redactor::new(with_deriv)
        .redact_ironwood_with(|mut bundle| {
            bundle.clear_bsk();
            // Wallet-side proving data is not used to review or sign the request.
            bundle.redact_actions(|mut action| action.clear_spend_witness());
            bundle.compact_resolvable_fields();
        })
        .finish()
        .serialize()
        .map_err(|e| format!("serialize PCZT: {e:?}"))?;

    let op_id: [u8; 32] = {
        let mut h = Sha256::new();
        h.update(b"vizor-demo-wasm-op:shielded:");
        h.update(account.account_commitment.as_bytes());
        h.update([target_network as u8]);
        h.update(amount_zat.to_le_bytes());
        h.update(memo_text.as_bytes());
        h.finalize().into()
    };
    let req_id: [u8; 32] = {
        let mut h = Sha256::new();
        h.update(op_id);
        h.update([0x01]);
        h.finalize().into()
    };

    let signing_req = SigningRequest::new(
        RequestId::new(req_id),
        target_network,
        account.account_commitment,
        pczt_bytes.clone(),
    )
    .map_err(|e| format!("SigningRequest: {e:?}"))?;
    let round_req = SigningRoundRequest::new(
        LogicalOperationId::new(op_id),
        target_network,
        account.account_commitment,
        vec![SigningRoundRequestChild::new(0, signing_req)],
    )
    .map_err(|e| format!("SigningRoundRequest: {e:?}"))?;
    let request_protobuf = round_req
        .encode()
        .map_err(|e| format!("encode SigningRoundRequest: {e:?}"))?;

    Ok(BuiltRequestOutput {
        request_protobuf_hex: hex::encode(&request_protobuf),
        round_digest_hex: hex::encode(round_req.round_digest().as_bytes()),
        pczt_hex: hex::encode(&pczt_bytes),
        recipient_address: recipient_ua,
        fee_zat,
        input_zat,
        change_zat,
        pool: "ironwood",
        pq_public_key_hex: None,
    })
}

/// Core Rust builder for a real synthetic Quantum-Safe / Bonsai v7 signing request
/// bound to ANY arbitrary ZIP-333 Vault `vv-account` QR carrying PQ key index 0.
pub fn build_quantum_request(
    account_input: &[u8],
    amount_zat: u64,
    memo_text: &str,
) -> Result<BuiltRequestOutput, String> {
    if amount_zat == 0 {
        return Err("Amount must be greater than 0 zatoshis".into());
    }
    if amount_zat > vizor_vault_protocol::signing_limits::MAX_MONEY {
        return Err("Amount exceeds Zcash maximum supply (21,000,000 ZEC)".into());
    }
    let account = decode_account(account_input)?;
    let pq_keys = account
        .pq_keys
        .as_ref()
        .ok_or_else(|| "Account QR does not carry ZIP-333 Quantum-Safe PQ keys".to_string())?;
    let pq_pk0: [u8; PQ_PUBLIC_KEY_BYTES] = *pq_keys
        .public_keys()
        .first()
        .ok_or_else(|| "Account PQ key list is empty".to_string())?;

    let params = schedule(account.network);
    let target = activation(params, NetworkUpgrade::Nu8)?;
    let policy = PqKeyPolicy::first_slice();
    let input_zat = amount_zat.saturating_add(1_000_000);
    let pk0_commitment = single_key::commitment(ParameterSet::Bonsai, &pq_pk0)
        .map_err(|e| format!("PQ key commitment: {e:?}"))?;
    let recipient_commitment =
        single_key::commitment(ParameterSet::Bonsai, &SYNTHETIC_PQ_RECIPIENT_KEY)
            .map_err(|e| format!("PQ recipient commitment: {e:?}"))?;

    let funding_txid: [u8; 32] = {
        let mut h = Sha256::new();
        h.update(b"vizor-demo-wasm-pq-fund:");
        h.update(pq_pk0);
        h.update(amount_zat.to_le_bytes());
        h.finalize().into()
    };
    let outpoint = OutPoint::new(funding_txid, 0);
    let spent_coin = PqTxOut::new(
        Zatoshis::from_u64(input_zat).map_err(|e| format!("input zat: {e:?}"))?,
        ParameterSet::Bonsai,
        pk0_commitment,
    );

    let make_builder = |change_val: u64| -> Result<Builder<Network, ()>, String> {
        let mut builder = Builder::new(
            params,
            target,
            BuildConfig::Standard {
                sapling_anchor: None,
                orchard_anchor: None,
                ironwood_anchor: None,
                orchard_padding: BundlePadding::DEFAULT,
                ironwood_padding: BundlePadding::DEFAULT,
            },
        )
        .with_expiry_height(target + 100);
        builder
            .add_transparent_pq_input_external::<Infallible>(
                &pq_pk0,
                outpoint.clone(),
                spent_coin.clone(),
            )
            .map_err(|e| format!("add PQ input: {e:?}"))?;
        builder
            .add_transparent_pq_output::<Infallible>(
                ParameterSet::Bonsai,
                &recipient_commitment,
                Zatoshis::from_u64(amount_zat).map_err(|e| format!("amount: {e:?}"))?,
            )
            .map_err(|e| format!("add PQ recipient output: {e:?}"))?;
        builder
            .add_transparent_pq_output::<Infallible>(
                ParameterSet::Bonsai,
                &pk0_commitment,
                Zatoshis::from_u64(change_val).map_err(|e| format!("change: {e:?}"))?,
            )
            .map_err(|e| format!("add PQ change output: {e:?}"))?;
        Ok(builder)
    };

    let rule = FeeRule::standard();
    let fee_zat = u64::from(
        make_builder(1)?
            .get_fee(&rule)
            .map_err(|e| format!("PQ fee: {e:?}"))?,
    );
    let change_zat = input_zat
        .checked_sub(amount_zat.saturating_add(fee_zat))
        .ok_or_else(|| "synthetic PQ input insufficient for amount + fee".to_string())?;

    let rng_seed: [u8; 32] = {
        let mut h = Sha256::new();
        h.update(b"vizor-demo-wasm-pq-pczt:");
        h.update(pq_pk0);
        h.update(amount_zat.to_le_bytes());
        h.update(memo_text.as_bytes());
        h.finalize().into()
    };
    let mut parts = make_builder(change_zat)?
        .build_for_pczt(StdRng::from_seed(rng_seed), &rule)
        .map_err(|e| format!("build PQ PCZT: {e:?}"))?
        .pczt_parts;

    let origin = KeyOrigin::new(
        *account.seed_fingerprint.as_bytes(),
        333,
        vec![
            params.network_type().coin_type(),
            account.account_index,
            u32::from(PqKeyScope::External.code()),
            0,
        ],
        policy.scheme.code(),
        policy.profile.code(),
    );
    let section = parts.pq_transparent.as_mut().ok_or("Missing PQ section")?;
    let [input] = section.inputs_mut() else {
        return Err("Expected one PQ input".into());
    };
    input
        .set_key_origin(&pq_pk0, origin.clone())
        .map_err(|e| format!("set PQ input key origin: {e:?}"))?;
    let [_, change] = section.outputs_mut() else {
        return Err("Expected PQ payment and change".into());
    };
    change
        .set_key_origin(&pq_pk0, origin)
        .map_err(|e| format!("set PQ change key origin: {e:?}"))?;

    let pczt_v3 =
        pczt::v3::Pczt::from_parts(parts, target).map_err(|e| format!("build v3 PCZT: {e:?}"))?;
    let pczt_bytes = pczt_v3.serialize();

    let op_id: [u8; 32] = {
        let mut h = Sha256::new();
        h.update(b"vizor-demo-wasm-op:quantum:");
        h.update(account.account_commitment.as_bytes());
        h.update(pq_pk0);
        h.update(amount_zat.to_le_bytes());
        h.update(memo_text.as_bytes());
        h.finalize().into()
    };
    let req_id: [u8; 32] = {
        let mut h = Sha256::new();
        h.update(op_id);
        h.update([0x02]);
        h.finalize().into()
    };

    let signing_req = SigningRequest::new(
        RequestId::new(req_id),
        account.network,
        account.account_commitment,
        pczt_bytes.clone(),
    )
    .map_err(|e| format!("SigningRequest: {e:?}"))?;
    let round_req = SigningRoundRequest::new(
        LogicalOperationId::new(op_id),
        account.network,
        account.account_commitment,
        vec![SigningRoundRequestChild::new(0, signing_req)],
    )
    .map_err(|e| format!("SigningRoundRequest: {e:?}"))?;
    let request_protobuf = round_req
        .encode()
        .map_err(|e| format!("encode SigningRoundRequest: {e:?}"))?;

    Ok(BuiltRequestOutput {
        request_protobuf_hex: hex::encode(&request_protobuf),
        round_digest_hex: hex::encode(round_req.round_digest().as_bytes()),
        pczt_hex: hex::encode(&pczt_bytes),
        recipient_address: format!("pq:{}", hex::encode(&recipient_commitment[..12])),
        fee_zat,
        input_zat,
        change_zat,
        pool: "quantum",
        pq_public_key_hex: Some(hex::encode(pq_pk0)),
    })
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CryptoVerifyOutput {
    pub ok: bool,
    pub crypto_verified: bool,
    pub reason: Option<String>,
    pub round_digest_hex: String,
    pub signature_digest_hex: String,
    pub network: u8,
    pub account_short_id: String,
    pub signature_count: usize,
    pub pool: &'static str,
}

fn fail_verify(
    req: &SigningRoundRequest,
    sig_digest_hex: String,
    pool: &'static str,
    reason: impl Into<String>,
) -> CryptoVerifyOutput {
    CryptoVerifyOutput {
        ok: false,
        crypto_verified: false,
        reason: Some(reason.into()),
        round_digest_hex: hex::encode(req.round_digest().as_bytes()),
        signature_digest_hex: sig_digest_hex,
        network: req.network() as u8,
        account_short_id: hex::encode(&req.account_commitment().as_bytes()[..4]),
        signature_count: 0,
        pool,
    }
}

/// Cryptographically verifies a signed `vv-round-response` against the exact `vv-round-request`.
/// Fails closed on any binding mismatch, tampered RedPallas signature, or tampered Bonsai signature.
pub fn verify_round_response(
    request_protobuf: &[u8],
    response_protobuf: &[u8],
    expected_pq_pubkey: Option<&[u8; PQ_PUBLIC_KEY_BYTES]>,
) -> Result<CryptoVerifyOutput, String> {
    let req = SigningRoundRequest::decode(request_protobuf)
        .map_err(|e| format!("Invalid vv-round-request Protobuf: {e:?}"))?;
    // An HWKS authorization is a single opaque member, never a set of
    // PCZT action signatures. Only the full wallet has the original v7
    // transaction and switched account needed for cryptographic verification.
    if req.format() != vizor_vault_protocol::RequestFormat::Pczt {
        SigningRoundResponse::decode_for_request(response_protobuf, &req, false)
            .map_err(|e| format!("Invalid HWKS authorization: {e:?}"))?;
        return Err("HWKS verification requires the original wallet transaction".into());
    }
    let resp =
        SigningRoundResponse::decode_for_pending(response_protobuf, expected_pq_pubkey.is_some())
            .map_err(|e| format!("Invalid vv-round-response Protobuf: {e:?}"))?;

    let mut sig_hasher = Sha256::new();
    let mut total_sigs = 0usize;
    let mut primary_pool = "ironwood";
    for child in resp.children() {
        for sig in child.signatures() {
            total_sigs += 1;
            sig_hasher.update([sig.pool as u8]);
            sig_hasher.update(sig.action_index.to_le_bytes());
            sig_hasher.update(&sig.signature);
            primary_pool = match sig.pool {
                PoolId::QuantumSafe => "quantum",
                PoolId::Orchard => "orchard",
                PoolId::Ironwood => "ironwood",
                PoolId::Sapling => "sapling",
                PoolId::Transparent => "transparent",
            };
        }
    }
    let sig_digest_hex = hex::encode(sig_hasher.finalize());

    // 1. Structural & cryptographic binding check.
    if resp.operation_id() != req.operation_id() {
        return Ok(fail_verify(
            &req,
            sig_digest_hex,
            primary_pool,
            "Operation ID mismatch",
        ));
    }
    if resp.network() != req.network() {
        return Ok(fail_verify(
            &req,
            sig_digest_hex,
            primary_pool,
            "Network mismatch",
        ));
    }
    if resp.account_commitment() != req.account_commitment() {
        return Ok(fail_verify(
            &req,
            sig_digest_hex,
            primary_pool,
            "Account commitment mismatch",
        ));
    }
    if resp.round_digest() != req.round_digest() {
        return Ok(fail_verify(
            &req,
            sig_digest_hex,
            primary_pool,
            "Round digest mismatch",
        ));
    }
    if resp.children().len() != req.children().len() {
        return Ok(fail_verify(
            &req,
            sig_digest_hex,
            primary_pool,
            "Member count mismatch",
        ));
    }

    // 2. Cryptographic signature verification per child member.
    for (req_child, resp_child) in req.children().iter().zip(resp.children().iter()) {
        let pczt_bytes = req_child.request().pczt();
        let has_pq = resp_child
            .signatures()
            .iter()
            .any(|s| s.pool == PoolId::QuantumSafe);

        if has_pq {
            let params = schedule(req.network());
            let mut pczt_v3 = match pczt::v3::Pczt::parse(
                pczt_bytes,
                &params,
                activation(params, NetworkUpgrade::Nu8)?,
            ) {
                Ok(p) => p,
                Err(e) => {
                    return Ok(fail_verify(
                        &req,
                        sig_digest_hex,
                        primary_pool,
                        format!("Invalid v3 PQ PCZT: {e:?}"),
                    ));
                }
            };
            let mut messages: Vec<(Vec<u8>, [u8; 32], &'static [u8])> = Vec::new();
            if let Err(e) = pczt_v3.sign_bonsai(|request| {
                messages.push((
                    request.public_key().to_vec(),
                    *request.digest(),
                    request.signing_context(),
                ));
                Ok::<Option<Vec<u8>>, ()>(None)
            }) {
                return Ok(fail_verify(
                    &req,
                    sig_digest_hex,
                    primary_pool,
                    format!("Failed to derive v7 PQ sighashes: {e:?}"),
                ));
            }
            if messages.is_empty() {
                return Ok(fail_verify(
                    &req,
                    sig_digest_hex,
                    primary_pool,
                    "v3 PQ PCZT has no unsigned PQ inputs",
                ));
            }
            let expected_coords: BTreeSet<(u8, u32)> = (0..messages.len())
                .map(|i| (PoolId::QuantumSafe as u8, i as u32))
                .collect();
            let mut actual_coords: BTreeSet<(u8, u32)> = BTreeSet::new();
            for sig in resp_child.signatures() {
                if sig.pool != PoolId::QuantumSafe {
                    return Ok(fail_verify(
                        &req,
                        sig_digest_hex,
                        primary_pool,
                        "Mixed non-PQ signature in Quantum-Safe response",
                    ));
                }
                if !actual_coords.insert((sig.pool as u8, sig.action_index)) {
                    return Ok(fail_verify(
                        &req,
                        sig_digest_hex,
                        primary_pool,
                        "Duplicate PQ signature coordinate",
                    ));
                }
            }
            if actual_coords != expected_coords {
                return Ok(fail_verify(
                    &req,
                    sig_digest_hex,
                    primary_pool,
                    format!(
                        "Signature set mismatch: expected {} PQ signatures, got {}",
                        expected_coords.len(),
                        actual_coords.len()
                    ),
                ));
            }
            for sig in resp_child.signatures() {
                let idx = sig.action_index as usize;
                let Some((pk, digest, ctx)) = messages.get(idx) else {
                    return Ok(fail_verify(
                        &req,
                        sig_digest_hex,
                        primary_pool,
                        format!("PQ signature action index {idx} out of range"),
                    ));
                };
                if let Some(expected_pk) = expected_pq_pubkey
                    && pk.as_slice() != expected_pk.as_slice()
                {
                    return Ok(fail_verify(
                        &req,
                        sig_digest_hex,
                        primary_pool,
                        "PQ public key does not match connected account",
                    ));
                }
                if !transparent::pq::bonsai::is_canonical(pk, digest, ctx, &sig.signature) {
                    return Ok(fail_verify(
                        &req,
                        sig_digest_hex,
                        primary_pool,
                        "Bonsai PQ signature cryptographic verification failed",
                    ));
                }
            }
        } else {
            let pczt = match pczt::Pczt::parse(pczt_bytes) {
                Ok(p) => p,
                Err(e) => {
                    return Ok(fail_verify(
                        &req,
                        sig_digest_hex,
                        primary_pool,
                        format!("Invalid PCZT: {e:?}"),
                    ));
                }
            };
            // Derive the exact set of unsigned spend coordinates required by the request PCZT.
            let mut expected_coords: BTreeSet<(u8, u32)> = BTreeSet::new();
            for (idx, action) in pczt.orchard().actions().iter().enumerate() {
                if action.spend().spend_auth_sig().is_none() {
                    expected_coords.insert((PoolId::Orchard as u8, idx as u32));
                }
            }
            for (idx, action) in pczt.ironwood().actions().iter().enumerate() {
                if action.spend().spend_auth_sig().is_none() {
                    expected_coords.insert((PoolId::Ironwood as u8, idx as u32));
                }
            }
            if expected_coords.is_empty() {
                return Ok(fail_verify(
                    &req,
                    sig_digest_hex,
                    primary_pool,
                    "PCZT has no unsigned shielded spend actions",
                ));
            }
            let mut actual_coords: BTreeSet<(u8, u32)> = BTreeSet::new();
            for sig in resp_child.signatures() {
                if !actual_coords.insert((sig.pool as u8, sig.action_index)) {
                    return Ok(fail_verify(
                        &req,
                        sig_digest_hex,
                        primary_pool,
                        "Duplicate signature coordinate",
                    ));
                }
            }
            if actual_coords != expected_coords {
                return Ok(fail_verify(
                    &req,
                    sig_digest_hex,
                    primary_pool,
                    format!(
                        "Signature set mismatch: expected {} required spends, got {}",
                        expected_coords.len(),
                        actual_coords.len()
                    ),
                ));
            }

            let mut signer = match Signer::new(pczt) {
                Ok(s) => s,
                Err(e) => {
                    return Ok(fail_verify(
                        &req,
                        sig_digest_hex,
                        primary_pool,
                        format!("PCZT Signer init failed: {e:?}"),
                    ));
                }
            };
            for sig in resp_child.signatures() {
                let value_pool = match sig.pool {
                    PoolId::Orchard => orchard::ValuePool::Orchard,
                    PoolId::Ironwood => orchard::ValuePool::Ironwood,
                    other => {
                        return Ok(fail_verify(
                            &req,
                            sig_digest_hex,
                            primary_pool,
                            format!("Unsupported pool for RedPallas verification: {other:?}"),
                        ));
                    }
                };
                let compact = match sig.compact() {
                    Ok(c) => c,
                    Err(_) => {
                        return Ok(fail_verify(
                            &req,
                            sig_digest_hex,
                            primary_pool,
                            "Invalid 64-byte RedPallas signature length",
                        ));
                    }
                };
                if let Err(e) = signer.apply_orchard_spend_auth_signature(
                    &SpendAuthSignature::from_parts(value_pool, sig.action_index as usize, compact),
                ) {
                    return Ok(fail_verify(
                        &req,
                        sig_digest_hex,
                        primary_pool,
                        format!("RedPallas spend-auth signature verification failed: {e:?}"),
                    ));
                }
            }
        }
    }

    Ok(CryptoVerifyOutput {
        ok: true,
        crypto_verified: true,
        reason: None,
        round_digest_hex: hex::encode(req.round_digest().as_bytes()),
        signature_digest_hex: sig_digest_hex,
        network: req.network() as u8,
        account_short_id: hex::encode(&req.account_commitment().as_bytes()[..4]),
        signature_count: total_sigs,
        pool: primary_pool,
    })
}

// ---------------------------------------------------------------------------
// WASM Bindings
// ---------------------------------------------------------------------------

#[wasm_bindgen]
pub fn build_orchard_request_json(
    account_bytes: &[u8],
    amount_zat: u64,
    memo: &str,
    wrong_network: bool,
) -> Result<String, JsValue> {
    let out = build_orchard_request(account_bytes, amount_zat, memo, wrong_network)
        .map_err(|e| JsValue::from_str(&e))?;
    serde_json::to_string(&out).map_err(|e| JsValue::from_str(&e.to_string()))
}

#[wasm_bindgen]
pub fn build_quantum_request_json(
    account_bytes: &[u8],
    amount_zat: u64,
    memo: &str,
) -> Result<String, JsValue> {
    let out = build_quantum_request(account_bytes, amount_zat, memo)
        .map_err(|e| JsValue::from_str(&e))?;
    serde_json::to_string(&out).map_err(|e| JsValue::from_str(&e.to_string()))
}

#[wasm_bindgen]
pub fn verify_round_response_json(
    request_protobuf: &[u8],
    response_protobuf: &[u8],
    expected_pq_pubkey_hex: &str,
) -> Result<String, JsValue> {
    let pq_pk = if expected_pq_pubkey_hex.trim().is_empty() {
        None
    } else {
        let bytes = hex::decode(expected_pq_pubkey_hex.trim())
            .map_err(|e| JsValue::from_str(&format!("invalid pq pubkey hex: {e}")))?;
        let fixed: [u8; PQ_PUBLIC_KEY_BYTES] = bytes
            .try_into()
            .map_err(|_| JsValue::from_str("pq pubkey must be 40 bytes"))?;
        Some(fixed)
    };
    let out = verify_round_response(request_protobuf, response_protobuf, pq_pk.as_ref())
        .map_err(|e| JsValue::from_str(&e))?;
    serde_json::to_string(&out).map_err(|e| JsValue::from_str(&e.to_string()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use orchard::keys::SpendAuthorizingKey;
    use secrecy::SecretVec;
    use vizor_vault_protocol::{
        ActionSignature, ReviewHash, SeedFingerprint, pq_keys::AccountPqKeys,
        signing_round::SigningRoundResponseItem,
    };
    use zakura_pq_keys::{PqKeyIndex, PqKeyOrigin, PqSignRequest, PqSigner as _, SeedPqSigner};
    use zcash_keys::keys::UnifiedSpendingKey;

    #[test]
    fn hwks_never_passes_as_a_verified_pczt() {
        use vizor_vault_protocol::{AccountCommitment, BONSAI_LITE_SIGNATURE_BYTES, RequestFormat};
        for (format, kind, item) in [
            (
                RequestFormat::HwksKeySwitch,
                1,
                SigningRoundResponseItem::key_switch(vec![1; 56_278]).unwrap(),
            ),
            (
                RequestFormat::HwksPqShielded,
                3,
                SigningRoundResponseItem::pq_shielded(vec![2; BONSAI_LITE_SIGNATURE_BYTES])
                    .unwrap(),
            ),
        ] {
            let account = AccountCommitment::new([3; 32]);
            let network = NetworkId::Testnet;
            let body = [b"HWKS\x10".as_slice(), &[kind]].concat();
            let child = SigningRequest::with_format(
                RequestId::new([4; 32]),
                network,
                account,
                format,
                body,
            )
            .unwrap();
            let request = SigningRoundRequest::new(
                LogicalOperationId::new([5; 32]),
                network,
                account,
                vec![SigningRoundRequestChild::new(0, child)],
            )
            .unwrap();
            let response =
                SigningRoundResponse::new(&request, ReviewHash::new([6; 32]), vec![item]).unwrap();
            let error = verify_round_response(
                &request.encode().unwrap(),
                &response.encode().unwrap(),
                None,
            )
            .err()
            .expect("must not verify an opaque authorization");
            assert!(error.contains("original wallet transaction"));
        }
    }

    #[test]
    fn vault_networks_and_exports() {
        use vizor_vault_core::{
            address_check::{AddressVerdict, verify_address},
            signing_round_verification::{
                SigningRoundLimits, SigningRoundPrepareError, prepare_request,
            },
            spend::SpendPolicy,
        };
        use vizor_vault_store::native_vault::VaultDraft;
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let restore = || {
                // Public BIP-39 zero-entropy test vector.
                let mut words = [0; 24];
                words[23] = 102;
                VaultDraft::restore_for_network(&words, network)
                    .unwrap()
                    .complete_restore()
                    .unwrap()
            };
            let identity = restore().process_viewing_identity().unwrap();
            let context = identity.signing_account();
            let policy = |req: &SigningRoundRequest| {
                let branch = vizor_vault_core::TransactionBranch::from_pczt(
                    req.children()[0].request().pczt(),
                    vizor_vault_core::spend::PROVISIONAL_MAX_SIGNER_PCZT_BYTES,
                )
                .unwrap();
                SpendPolicy::provisional_exact(network, branch)
            };
            let limits = || SigningRoundLimits::for_signing_request().unwrap();
            for quantum in [false, true] {
                let keys = quantum.then(|| restore().pq_account_keys(None, &identity).unwrap());
                let pk = keys.as_ref().map(|k| k.public_keys()[0]);
                let export = identity.account_export().unwrap().with_pq_keys(keys);
                assert!(export.shielded_pq_keys.is_some());
                let input = Message::AccountExport(export).encode_zeroizing().unwrap();
                let mut tampered = input.clone();
                *tampered.last_mut().unwrap() ^= 1;
                assert!(decode_account(&tampered).is_err());
                let address = derive_unified_address_from_account(&input).unwrap();
                assert_eq!(
                    address,
                    context.account_context().orchard_receive_address([0; 11])
                );
                assert_eq!(
                    verify_address(context.account_context(), &address, |_| true)
                        .unwrap()
                        .verdict(),
                    AddressVerdict::OwnedReceive
                );

                let wrong = build_orchard_request(&input, 25_000_000, "demo", true).unwrap();
                let wrong =
                    SigningRoundRequest::decode(&hex::decode(wrong.request_protobuf_hex).unwrap())
                        .unwrap();
                assert!(matches!(
                    prepare_request(context, policy(&wrong), wrong, limits()),
                    Err(SigningRoundPrepareError::NetworkMismatch)
                ));

                let mut requests =
                    vec![build_orchard_request(&input, 25_000_000, "demo", false).unwrap()];
                if quantum {
                    requests.push(build_quantum_request(&input, 25_000_000, "").unwrap());
                } else {
                    assert!(build_quantum_request(&input, 25_000_000, "").is_err());
                }
                for built in requests {
                    let bytes = hex::decode(built.request_protobuf_hex).unwrap();
                    let request = SigningRoundRequest::decode(&bytes).unwrap();
                    let policy = policy(&request);
                    assert_eq!(
                        policy.consensus_branch.rules(),
                        if built.pool == "quantum" {
                            vizor_vault_core::SupportedConsensusBranch::Nu8
                        } else {
                            vizor_vault_core::SupportedConsensusBranch::Nu7
                        }
                    );
                    let verifier =
                        prepare_request(context, policy, request.clone(), limits()).unwrap();
                    let prepared = identity
                        .prepare_signing_request(policy, request, limits())
                        .unwrap();
                    let binding = prepared.review().binding();
                    let operation = prepared.approve(binding).unwrap();
                    let lease = *operation.lease_bytes();
                    let signed = restore().finish_signing_round(operation, &lease).unwrap();
                    let response = signed.response().encode().unwrap();
                    verifier.verify_response(&response).unwrap();
                    let expected = if built.pool == "quantum" {
                        pk.as_ref()
                    } else {
                        None
                    };
                    let result = verify_round_response(&bytes, &response, expected).unwrap();
                    assert!(result.ok && result.crypto_verified, "{:?}", result.reason);
                }
            }
        }
    }

    fn arbitrary_testnet_account(seed: [u8; 32], with_pq: bool) -> (Vec<u8>, Option<[u8; 40]>) {
        let params = schedule(NetworkId::Testnet);
        let usk = UnifiedSpendingKey::from_seed(&params, &seed, zip32::AccountId::ZERO).unwrap();
        let ufvk = usk.to_unified_full_viewing_key().encode(&params).unwrap();
        let fp = zip32::fingerprint::SeedFingerprint::from_seed(&seed)
            .unwrap()
            .to_bytes();

        let mut account = AccountExport::new(NetworkId::Testnet, 0, SeedFingerprint(fp), ufvk)
            .unwrap()
            .with_display_name(Some("Arbitrary Phone".into()))
            .unwrap();

        let pq_pk0 = if with_pq {
            let secret = SecretVec::new(seed.to_vec());
            let mut signer = SeedPqSigner::new(
                &secret,
                &params,
                activation(params, NetworkUpgrade::Nu8).unwrap(),
            )
            .unwrap();
            let pk0 = signer
                .keygen_public(
                    zip32::AccountId::ZERO,
                    PqKeyPolicy::first_slice(),
                    PqKeyIndex::ZERO..PqKeyIndex::new(1).unwrap(),
                )
                .unwrap()[0]
                .public_key;
            let pq = AccountPqKeys::new(vec![pk0]).unwrap();
            let digest = pq.binding_digest(&account.account_commitment).unwrap();
            let secret = usk
                .transparent()
                .derive_external_secret_key(NonHardenedChildIndex::ZERO)
                .unwrap();
            let sig = secp256k1::ecdsa::sign(secp256k1::Message::from_digest(digest), &secret);
            account =
                account.with_pq_keys(Some(pq.with_binding_signature(sig.serialize_compact())));
            Some(pk0)
        } else {
            None
        };

        let cbor = Message::AccountExport(account).encode().unwrap();
        (cbor, pq_pk0)
    }

    #[test]
    fn arbitrary_ufvk_orchard_build_sign_and_verify_round_trip() {
        // Fresh arbitrary seed (not the sample fixture).
        let seed = [0x99u8; 32];
        let (acct_cbor, _) = arbitrary_testnet_account(seed, false);

        let built = build_orchard_request(&acct_cbor, 250_000, "Live arbitrary UFVK test", false)
            .expect("build_orchard_request");
        let req_cbor = hex::decode(&built.request_protobuf_hex).unwrap();
        let pczt_bytes = hex::decode(&built.pczt_hex).unwrap();
        let round_req = SigningRoundRequest::decode(&req_cbor).unwrap();

        // Sign with the real SpendingKey derived from `seed`.
        let params = schedule(NetworkId::Testnet);
        let sk = SpendingKey::from_zip32_seed(
            &seed,
            params.network_type().coin_type(),
            zip32::AccountId::ZERO,
        )
        .unwrap();
        let ask = SpendAuthorizingKey::from(&sk);

        let pczt = pczt::Pczt::parse(&pczt_bytes).unwrap();
        // The QR itself must already be witness-free, including the dummy spend.
        assert_eq!(round_req.children()[0].request().pczt(), pczt_bytes);
        let stripped = pczt::roles::redactor::Redactor::new(pczt.clone())
            .redact_ironwood_with(|mut bundle| {
                bundle.redact_actions(|mut action| action.clear_spend_witness());
            })
            .finish()
            .serialize()
            .unwrap();
        assert_eq!(stripped, pczt_bytes);
        let unsigned_indices: Vec<usize> = pczt
            .ironwood()
            .actions()
            .iter()
            .enumerate()
            .filter_map(|(idx, a)| a.spend().spend_auth_sig().is_none().then_some(idx))
            .collect();
        let mut signer = Signer::new(pczt).unwrap();
        for &idx in &unsigned_indices {
            signer.sign_ironwood(idx, &ask).unwrap();
        }
        let signed_pczt = signer.finish();

        let mut sigs = Vec::new();
        for &idx in &unsigned_indices {
            let sig = signed_pczt.ironwood().actions()[idx]
                .spend()
                .spend_auth_sig()
                .unwrap();
            let raw: [u8; 64] = sig.into();
            sigs.push(ActionSignature {
                pool: PoolId::Ironwood,
                action_index: idx as u32,
                signature: raw.into(),
            });
        }
        assert!(
            !sigs.is_empty(),
            "expected at least one signed Ironwood action"
        );

        let resp = SigningRoundResponse::new(
            &round_req,
            ReviewHash([0xAB; 32]),
            vec![SigningRoundResponseItem::new(sigs.clone())],
        )
        .unwrap();
        let resp_cbor = resp.encode().unwrap();

        // Valid RedPallas signature MUST pass cryptographic verification.
        let ok = verify_round_response(&req_cbor, &resp_cbor, None).unwrap();
        assert!(
            ok.ok && ok.crypto_verified,
            "expected valid RedPallas: {:?}",
            ok.reason
        );

        // Tamper 1 bit of the RedPallas signature -> MUST fail closed!
        let mut bad_sigs = sigs;
        let mut raw = bad_sigs[0].signature.to_vec();
        raw[0] ^= 0x01;
        bad_sigs[0].signature = raw.into();
        let bad_resp = SigningRoundResponse::new(
            &round_req,
            ReviewHash([0xAB; 32]),
            vec![SigningRoundResponseItem::new(bad_sigs)],
        )
        .unwrap();
        let bad = verify_round_response(&req_cbor, &bad_resp.encode().unwrap(), None).unwrap();
        assert!(
            !bad.ok && !bad.crypto_verified,
            "tampered RedPallas must fail"
        );
    }

    #[test]
    fn arbitrary_ufvk_quantum_bonsai_build_sign_and_verify_round_trip() {
        let seed = [0x77u8; 32];
        let (acct_cbor, pq_pk0) = arbitrary_testnet_account(seed, true);
        let pq_pk0 = pq_pk0.unwrap();

        let built = build_quantum_request(&acct_cbor, 500_000, "Quantum Bonsai test")
            .expect("build_quantum_request");
        let req_cbor = hex::decode(&built.request_protobuf_hex).unwrap();
        let pczt_bytes = hex::decode(&built.pczt_hex).unwrap();
        let round_req = SigningRoundRequest::decode(&req_cbor).unwrap();

        // Sign the v3/v7 PCZT using real SeedPqSigner (ZIP-333 Bonsai).
        let params = schedule(NetworkId::Testnet);
        let secret = SecretVec::new(seed.to_vec());
        let mut pq_signer = SeedPqSigner::new(
            &secret,
            &params,
            activation(params, NetworkUpgrade::Nu8).unwrap(),
        )
        .unwrap();

        let mut pczt_v3 = pczt::v3::Pczt::parse(
            &pczt_bytes,
            &params,
            activation(params, NetworkUpgrade::Nu8).unwrap(),
        )
        .unwrap();
        let mut sigs = Vec::new();
        pczt_v3
            .sign_bonsai(|request| {
                let origin = PqKeyOrigin {
                    network: params.network_type(),
                    account: zip32::AccountId::ZERO,
                    policy: PqKeyPolicy::first_slice(),
                    scope: PqKeyScope::External,
                    index: PqKeyIndex::ZERO,
                };
                let signed = pq_signer
                    .sign(&[PqSignRequest {
                        origin,
                        message: request.digest().to_vec(),
                        ctx: request.signing_context().to_vec(),
                    }])
                    .unwrap();
                sigs.push(ActionSignature {
                    pool: PoolId::QuantumSafe,
                    action_index: request.pq_input() as u32,
                    signature: signed[0].0.clone().into(),
                });
                Ok::<Option<Vec<u8>>, ()>(None)
            })
            .unwrap();
        assert_eq!(sigs.len(), 1);

        let resp = SigningRoundResponse::new_for_pending(
            &round_req,
            ReviewHash([0xCD; 32]),
            vec![SigningRoundResponseItem::new(sigs.clone())],
            vec![],
            true,
        )
        .unwrap();
        let resp_cbor = resp.encode().unwrap();

        // Valid 7,812-byte Bonsai signature MUST pass cryptographic verification.
        let ok = verify_round_response(&req_cbor, &resp_cbor, Some(&pq_pk0)).unwrap();
        assert!(
            ok.ok && ok.crypto_verified,
            "expected valid Bonsai: {:?}",
            ok.reason
        );

        // Tamper 1 bit of the 7,812-byte Bonsai signature -> MUST fail closed!
        let mut bad_sigs = sigs;
        let mut raw = bad_sigs[0].signature.to_vec();
        raw[100] ^= 0x01;
        bad_sigs[0].signature = raw.into();
        let bad_resp = SigningRoundResponse::new_for_pending(
            &round_req,
            ReviewHash([0xCD; 32]),
            vec![SigningRoundResponseItem::new(bad_sigs)],
            vec![],
            true,
        )
        .unwrap();
        let bad =
            verify_round_response(&req_cbor, &bad_resp.encode().unwrap(), Some(&pq_pk0)).unwrap();
        assert!(!bad.ok && !bad.crypto_verified, "tampered Bonsai must fail");
    }

    #[test]
    fn forged_transplanted_or_transparentless_pq_bindings_fail_closed() {
        use zcash_address::unified::{Encoding, Fvk, Revision, Ufvk, Uitem};

        let seed_a = [0x77u8; 32];
        let seed_b = [0x42u8; 32];
        let params = schedule(NetworkId::Testnet);

        let usk_a =
            UnifiedSpendingKey::from_seed(&params, &seed_a, zip32::AccountId::ZERO).unwrap();
        let ufvk_a = usk_a.to_unified_full_viewing_key().encode(&params).unwrap();
        let fp_a = zip32::fingerprint::SeedFingerprint::from_seed(&seed_a)
            .unwrap()
            .to_bytes();
        let base_a = AccountExport::new(NetworkId::Testnet, 0, SeedFingerprint(fp_a), ufvk_a)
            .unwrap()
            .with_display_name(Some("Binding Test".into()))
            .unwrap();

        let derive_pk0 = |seed: [u8; 32]| -> [u8; 40] {
            let secret = SecretVec::new(seed.to_vec());
            let mut signer = SeedPqSigner::new(
                &secret,
                &params,
                activation(params, NetworkUpgrade::Nu8).unwrap(),
            )
            .unwrap();
            signer
                .keygen_public(
                    zip32::AccountId::ZERO,
                    PqKeyPolicy::first_slice(),
                    PqKeyIndex::ZERO..PqKeyIndex::new(1).unwrap(),
                )
                .unwrap()[0]
                .public_key
        };
        let pk_a = derive_pk0(seed_a);
        let pk_b = derive_pk0(seed_b);

        let pq_a = AccountPqKeys::new(vec![pk_a]).unwrap();
        let digest_a = pq_a.binding_digest(&base_a.account_commitment).unwrap();
        let sk_a = usk_a
            .transparent()
            .derive_external_secret_key(NonHardenedChildIndex::ZERO)
            .unwrap();
        let valid_sig = secp256k1::ecdsa::sign(secp256k1::Message::from_digest(digest_a), &sk_a)
            .serialize_compact();

        // 1. Flipped byte in PQ binding signature must be rejected.
        let mut flipped_sig = valid_sig;
        flipped_sig[63] ^= 0x01;
        let forged_export = base_a
            .clone()
            .with_pq_keys(Some(pq_a.clone().with_binding_signature(flipped_sig)));
        let forged_bytes = Message::AccountExport(forged_export).encode().unwrap();
        let err = build_quantum_request(&forged_bytes, 500_000, "")
            .err()
            .expect("forged PQ signature must fail");
        assert!(err.contains("PQ"), "unexpected error: {err}");
        assert!(derive_unified_address_from_account(&forged_bytes).is_err());

        // 2. Transplanted PQ public key signed for a different key list must be rejected.
        let transplanted_export = base_a.clone().with_pq_keys(Some(
            AccountPqKeys::new(vec![pk_b])
                .unwrap()
                .with_binding_signature(valid_sig),
        ));
        let transplanted_bytes = Message::AccountExport(transplanted_export)
            .encode()
            .unwrap();
        let err = build_quantum_request(&transplanted_bytes, 500_000, "")
            .err()
            .expect("transplanted PQ key must fail");
        assert!(err.contains("PQ"), "unexpected error: {err}");

        // 3. Account UFVK without a transparent key cannot authenticate PQ keys.
        let orchard_only_ufvk = Ufvk::try_from_items(
            Revision::R0,
            vec![Uitem::Data(Fvk::Orchard(
                usk_a
                    .to_unified_full_viewing_key()
                    .orchard()
                    .unwrap()
                    .to_bytes(),
            ))],
        )
        .unwrap()
        .encode(&params.network_type());
        let no_t_export = AccountExport::new(
            NetworkId::Testnet,
            0,
            SeedFingerprint(fp_a),
            orchard_only_ufvk,
        )
        .unwrap()
        .with_pq_keys(Some(pq_a.with_binding_signature(valid_sig)));
        let no_t_bytes = Message::AccountExport(no_t_export).encode().unwrap();
        let err = build_quantum_request(&no_t_bytes, 500_000, "")
            .err()
            .expect("transparent-less UFVK must fail");
        assert!(
            err.contains("transparent key"),
            "expected transparent key rejection, got: {err}"
        );
    }

    #[test]
    fn partial_signature_subset_fails_closed() {
        // Build a 2-spend Ironwood PCZT requiring 2 distinct RedPallas signatures,
        // sign both spends, and verify that dropping 1 valid signature fails closed.
        let seed = [0x55u8; 32];
        let params = schedule(NetworkId::Testnet);
        let sk = SpendingKey::from_zip32_seed(
            &seed,
            params.network_type().coin_type(),
            zip32::AccountId::ZERO,
        )
        .unwrap();
        let fvk = FullViewingKey::from(&sk);
        let ask = SpendAuthorizingKey::from(&sk);

        let mut tree =
            ShardTree::<_, 32, 16>::new(MemoryShardStore::<MerkleHashOrchard, u32>::empty(), 100);
        let mut notes = Vec::new();
        for i in 0u32..2 {
            let addr = fvk.address_at(i, Scope::External);
            let value = orchard::value::NoteValue::from_raw(300_000);
            let mut counter = 0u32;
            let rho = loop {
                let mut h = Sha256::new();
                h.update(b"partial-subset-test-rho");
                h.update(i.to_le_bytes());
                h.update(counter.to_le_bytes());
                let cand: [u8; 32] = h.finalize().into();
                if let Some(r) =
                    Option::<orchard::note::Rho>::from(orchard::note::Rho::from_bytes(&cand))
                {
                    break r;
                }
                counter += 1;
            };
            let rseed_bytes: [u8; 32] = Sha256::digest([i as u8; 32]).into();
            let rseed = orchard::note::RandomSeed::from_bytes(rseed_bytes, &rho)
                .into_option()
                .unwrap();
            let note =
                orchard::Note::from_parts(addr, value, rho, rseed, orchard::note::NoteVersion::V3)
                    .into_option()
                    .unwrap();
            let cmx: orchard::note::ExtractedNoteCommitment = note.commitment().into();
            tree.append(MerkleHashOrchard::from_cmx(&cmx), Retention::Marked)
                .unwrap();
            notes.push(note);
        }
        tree.checkpoint(u32::from(activation(params, NetworkUpgrade::Nu8).unwrap()) - 1)
            .unwrap();
        let path0: orchard::tree::MerklePath = tree
            .witness_at_checkpoint_depth(0u64.into(), 0)
            .unwrap()
            .unwrap()
            .into();
        let path1: orchard::tree::MerklePath = tree
            .witness_at_checkpoint_depth(1u64.into(), 0)
            .unwrap()
            .unwrap()
            .into();
        let anchor: orchard::Anchor = path0.root(notes[0].commitment().into()).into();

        let recipient_fvk = FullViewingKey::from(
            &SpendingKey::from_zip32_seed(
                &SYNTHETIC_RECIPIENT_SEED,
                params.network_type().coin_type(),
                zip32::AccountId::ZERO,
            )
            .unwrap(),
        );
        let make_b = |change: u64| {
            let mut b = Builder::new(
                params,
                activation(params, NetworkUpgrade::Nu8).unwrap(),
                BuildConfig::Standard {
                    sapling_anchor: None,
                    orchard_anchor: None,
                    ironwood_anchor: Some(anchor),
                    orchard_padding: BundlePadding::DEFAULT,
                    ironwood_padding: BundlePadding::DEFAULT,
                },
            );
            b.add_ironwood_spend::<Infallible>(fvk.clone(), notes[0], path0.clone())
                .unwrap();
            b.add_ironwood_spend::<Infallible>(fvk.clone(), notes[1], path1.clone())
                .unwrap();
            b.add_ironwood_output::<Infallible>(
                Some(fvk.to_ovk(Scope::External)),
                recipient_fvk.address_at(1u32, Scope::External),
                Zatoshis::const_from_u64(400_000),
                MemoBytes::empty(),
            )
            .unwrap();
            b.add_ironwood_output::<Infallible>(
                Some(fvk.to_ovk(Scope::Internal)),
                fvk.address_at(0u32, Scope::Internal),
                Zatoshis::from_u64(change).unwrap(),
                MemoBytes::empty(),
            )
            .unwrap();
            b
        };
        let rule = FeeRule::standard();
        let fee = make_b(0).get_fee(&rule).unwrap().into_u64();
        let built = make_b(600_000 - 400_000 - fee)
            .build_for_pczt(StdRng::from_seed([0x33; 32]), &rule)
            .unwrap();
        let pczt = IoFinalizer::new(Creator::build_from_parts(built.pczt_parts).unwrap())
            .finalize_io()
            .unwrap();
        let pczt_bytes = pczt.serialize().unwrap();

        let (acct_cbor, _) = arbitrary_testnet_account(seed, false);
        let acct = decode_account(&acct_cbor).unwrap();
        let signing_req = SigningRequest::new(
            RequestId::new([0x44; 32]),
            NetworkId::Testnet,
            acct.account_commitment,
            pczt_bytes.clone(),
        )
        .unwrap();
        let round_req = SigningRoundRequest::new(
            LogicalOperationId::new([0x45; 32]),
            NetworkId::Testnet,
            acct.account_commitment,
            vec![SigningRoundRequestChild::new(0, signing_req)],
        )
        .unwrap();
        let req_cbor = round_req.encode().unwrap();

        let parsed = pczt::Pczt::parse(&pczt_bytes).unwrap();
        let unsigned: Vec<usize> = parsed
            .ironwood()
            .actions()
            .iter()
            .enumerate()
            .filter_map(|(i, a)| a.spend().spend_auth_sig().is_none().then_some(i))
            .collect();
        assert_eq!(unsigned.len(), 2, "expected 2 unsigned spends");

        let mut signer = Signer::new(parsed).unwrap();
        for idx in &unsigned {
            signer.sign_ironwood(*idx, &ask).unwrap();
        }
        let signed = signer.finish();
        let all_sigs: Vec<ActionSignature> = unsigned
            .iter()
            .map(|&idx| {
                let raw: [u8; 64] = signed.ironwood().actions()[idx]
                    .spend()
                    .spend_auth_sig()
                    .unwrap()
                    .into();
                ActionSignature {
                    pool: PoolId::Ironwood,
                    action_index: idx as u32,
                    signature: raw.into(),
                }
            })
            .collect();

        // Full 2-signature set passes.
        let full_resp = SigningRoundResponse::new(
            &round_req,
            ReviewHash([0x66; 32]),
            vec![SigningRoundResponseItem::new(all_sigs.clone())],
        )
        .unwrap();
        let full_res =
            verify_round_response(&req_cbor, &full_resp.encode().unwrap(), None).unwrap();
        assert!(full_res.ok && full_res.crypto_verified);

        // Partial 1-signature subset MUST fail closed!
        let partial_resp = SigningRoundResponse::new(
            &round_req,
            ReviewHash([0x66; 32]),
            vec![SigningRoundResponseItem::new(vec![all_sigs[0].clone()])],
        )
        .unwrap();
        let partial_res =
            verify_round_response(&req_cbor, &partial_resp.encode().unwrap(), None).unwrap();
        assert!(!partial_res.ok && !partial_res.crypto_verified);
        assert!(
            partial_res
                .reason
                .as_deref()
                .unwrap_or("")
                .contains("Signature set mismatch"),
            "unexpected reason: {:?}",
            partial_res.reason
        );
    }

    fn assert_ironwood_spend_fvk(request: &SigningRoundRequest, fvk: &FullViewingKey) {
        let pczt = pczt::Pczt::parse(request.children()[0].request().pczt()).unwrap();
        pczt::roles::verifier::Verifier::new(pczt)
            .with_ironwood::<(), _>(|bundle| {
                let spend = bundle
                    .actions()
                    .iter()
                    .map(|action| action.spend())
                    .find(|spend| spend.spend_auth_sig().is_none())
                    .expect("demo account spend");
                assert!(spend.fvk().as_ref() == Some(fvk), "expected account FVK");
                Ok(())
            })
            .unwrap();
    }

    #[test]
    fn demo_fixtures_match_binary_qr_frames() {
        use vizor_vault_core::{
            signing_round_verification::SigningRoundLimits, spend::SpendPolicy,
        };
        use vizor_vault_protocol::QrFrameEncoder;
        use vizor_vault_store::native_vault::VaultDraft;

        let fixtures_dir =
            std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../tests/fixtures");
        let update = std::env::var_os("UPDATE_DEMO_FIXTURES").is_some();

        for (name, network, quantum) in [
            ("mainnet-ironwood", NetworkId::Mainnet, false),
            ("testnet-quantum", NetworkId::Testnet, true),
        ] {
            let restore = || {
                let mut words = [0; 24];
                words[23] = 102;
                VaultDraft::restore_for_network(&words, network)
                    .unwrap()
                    .complete_restore()
                    .unwrap()
            };
            let identity = restore().process_viewing_identity().unwrap();
            let keys = quantum.then(|| restore().pq_account_keys(None, &identity).unwrap());
            let export = identity.account_export().unwrap().with_pq_keys(keys);
            let account_pb = Message::AccountExport(export).encode_zeroizing().unwrap();
            let addr = derive_unified_address_from_account(&account_pb).unwrap();

            let built = if quantum {
                build_quantum_request(&account_pb, 25_000_000, "").unwrap()
            } else {
                build_orchard_request(&account_pb, 25_000_000, "Vizor Vault demo", false).unwrap()
            };
            let req_pb = hex::decode(&built.request_protobuf_hex).unwrap();
            let request = SigningRoundRequest::decode(&req_pb).unwrap();
            let branch = vizor_vault_core::TransactionBranch::from_pczt(
                request.children()[0].request().pczt(),
                vizor_vault_core::spend::PROVISIONAL_MAX_SIGNER_PCZT_BYTES,
            )
            .unwrap();
            let policy = SpendPolicy::provisional_exact(network, branch);
            let limits = SigningRoundLimits::for_signing_request().unwrap();
            let prepared = identity
                .prepare_signing_request(policy, request.clone(), limits)
                .unwrap();
            let binding = prepared.review().binding();
            let operation = prepared.approve(binding).unwrap();
            let lease = *operation.lease_bytes();
            let signed = restore().finish_signing_round(operation, &lease).unwrap();

            let req_enc = QrFrameEncoder::for_signing_round_request(&request, 360).unwrap();
            let req_frames: Vec<String> = (1..=req_enc.fragment_count() as u32)
                .map(|seq| hex::encode(req_enc.frame_with_sequence(seq).unwrap().as_slice()))
                .collect();
            let resp_enc = QrFrameEncoder::for_signing_round_response(
                signed.response(),
                vizor_vault_protocol::signing_limits::RESPONSE_FRAGMENT_BYTES,
            )
            .unwrap();
            let resp_frames: Vec<String> = (1..=resp_enc.fragment_count() as u32)
                .map(|seq| hex::encode(resp_enc.frame_with_sequence(seq).unwrap().as_slice()))
                .collect();

            let payload = serde_json::json!({
                "account": hex::encode(&account_pb),
                "addr": addr,
                "req": req_frames,
                "resp": resp_frames,
            });
            let expected = serde_json::to_string_pretty(&payload).unwrap() + "\n";
            let path = fixtures_dir.join(format!("{name}.json"));
            if update {
                std::fs::write(&path, &expected).unwrap();
            } else {
                use vizor_vault_protocol::signing_round::{
                    SigningRoundRequestReassembler, SigningRoundRequestReceiveStatus,
                    SigningRoundResponseReassembler, SigningRoundResponseReceiveStatus,
                };
                let disk: serde_json::Value =
                    serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
                assert_eq!(disk["account"].as_str().unwrap(), hex::encode(&account_pb));
                assert_eq!(disk["addr"].as_str().unwrap(), addr);

                let mut req_rx = SigningRoundRequestReassembler::new_untimed();
                let mut reassembled_req = None;
                for frame_hex in disk["req"].as_array().unwrap() {
                    let frame = hex::decode(frame_hex.as_str().unwrap()).unwrap();
                    if let SigningRoundRequestReceiveStatus::Complete(r) =
                        req_rx.receive(&frame, std::time::Duration::ZERO).unwrap()
                    {
                        reassembled_req = Some(*r);
                    }
                }
                let reassembled_req = reassembled_req.expect("fixture req frames must reassemble");
                if !quantum {
                    // The signer under TestFlight review still requires the account FVK.
                    let account = decode_account(&account_pb).unwrap();
                    let fvk = decode_fvk(&account, schedule(network)).unwrap();
                    assert_ironwood_spend_fvk(&request, &fvk);
                    assert_ironwood_spend_fvk(&reassembled_req, &fvk);
                }
                let mut resp_rx = SigningRoundResponseReassembler::for_pending_untimed(quantum);
                let mut reassembled_resp = None;
                for frame_hex in disk["resp"].as_array().unwrap() {
                    let frame = hex::decode(frame_hex.as_str().unwrap()).unwrap();
                    if let SigningRoundResponseReceiveStatus::Complete(r) =
                        resp_rx.receive(&frame, std::time::Duration::ZERO).unwrap()
                    {
                        reassembled_resp = Some(*r);
                    }
                }
                let reassembled_resp =
                    reassembled_resp.expect("fixture resp frames must reassemble");
                let verifier = vizor_vault_core::signing_round_verification::prepare_request(
                    identity.signing_account(),
                    policy,
                    reassembled_req.clone(),
                    SigningRoundLimits::for_signing_request().unwrap(),
                )
                .unwrap();
                assert_eq!(
                    reassembled_resp.aggregate_review_hash().as_bytes(),
                    verifier.review().binding().as_bytes(),
                    "{name} review hash changed; regenerate with UPDATE_DEMO_FIXTURES=1"
                );
                let resp_bytes = reassembled_resp.encode().unwrap();
                verifier.verify_response(&resp_bytes).unwrap();
                let expected_pk = decode_account(&account_pb)
                    .unwrap()
                    .pq_keys
                    .as_ref()
                    .map(|k| k.public_keys()[0]);
                let verified = verify_round_response(
                    &reassembled_req.encode().unwrap(),
                    &resp_bytes,
                    expected_pk.as_ref(),
                )
                .unwrap();
                assert!(
                    verified.ok && verified.crypto_verified,
                    "{:?}",
                    verified.reason
                );
            }
        }
    }
}
