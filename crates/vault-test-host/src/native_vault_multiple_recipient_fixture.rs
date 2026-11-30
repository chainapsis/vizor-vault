//! Reproducible host evidence for the public entropy-zero native vault.

use std::{
    collections::{BTreeMap, BTreeSet},
    fs::{self, File},
    io::Read,
    path::Path,
    time::Duration,
};

use anyhow::{Context, Result, ensure};
use pczt::{
    Pczt,
    roles::{
        combiner::Combiner, redactor::Redactor, signer::extract_orchard_spend_auth_signatures,
        spend_finalizer::SpendFinalizer, tx_extractor::TransactionExtractor,
    },
};
use serde_json::json;
use vault_core::{
    AccountContext,
    multiple_recipient::{
        MultipleRecipientPolicy, sign_multiple_recipient_authorized,
        validate_multiple_recipient_signing_request,
    },
};
use vault_protocol::{
    AccountExport, Message, NetworkId, PoolId, ReceiveStatus, RequestId, SeedFingerprint,
    SigningRequest, SigningResponse, UrFragmentEncoder, UrReassembler,
};

use crate::{
    finalization::verify_and_finalize,
    fixture::{SYNTHETIC_VAULT_SEED, build_multiple_recipient_vault_fixture_for_seed, sha256},
    read_captured_response,
};

const REQUEST_ID: [u8; 32] = [0x71; 32];
const FRAGMENT_DATA_BYTES: usize = 250;
const PROFILE: &str = "multiple_recipient_v1";
const MAX_ACCOUNT_EXPORT_BYTES: usize = 4 * 1024;
const MAX_REQUEST_ENVELOPE_BYTES: usize = 96 * 1024;
const MAX_PCZT_BATCH_BYTES: usize = vault_protocol::MAX_PCZT_BYTES + 12;
const VIZOR_OWNER_KEY: &str = "vizor:send-lock-owner-v1";

type SignatureLocation = (u8, usize);
type SignatureMap = BTreeMap<SignatureLocation, [u8; 64]>;

/// Writes a fresh, public-only fixture and refuses to replace an existing path.
pub fn write_public_native_vault_fixture(destination: &Path) -> Result<()> {
    ensure!(!destination.exists(), "destination already exists");
    let fixture = build_multiple_recipient_vault_fixture_for_seed(
        &SYNTHETIC_VAULT_SEED,
        vault_core::multiple_recipient::MAX_RECIPIENTS,
    )?;
    let seed_fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(&SYNTHETIC_VAULT_SEED)
        .context("derive public vault seed fingerprint")?;
    let account = AccountExport::new(
        NetworkId::Testnet,
        0,
        SeedFingerprint::new(seed_fingerprint.to_bytes()),
        fixture.account_ufvk.clone(),
    )
    .map_err(|error| anyhow::anyhow!("construct account export: {error}"))?;
    let request = SigningRequest::new(
        RequestId::new(REQUEST_ID),
        NetworkId::Testnet,
        account.account_commitment,
        fixture.signer_pczt.clone(),
    )
    .map_err(|error| anyhow::anyhow!("construct signing request: {error}"))?;
    let context = AccountContext::from_ufvk(
        NetworkId::Testnet,
        &fixture.account_ufvk,
        account.account_commitment,
    )?;
    let validated = validate_multiple_recipient_signing_request(
        MultipleRecipientPolicy::bounded(NetworkId::Testnet),
        &request,
        &context,
    )?;
    ensure!(
        validated.effect_hash() == &fixture.effect_hash,
        "core and original PCZT effect hashes differ"
    );
    let review = validated.review().clone();
    let review_hash = *validated.review_hash();
    let response =
        sign_multiple_recipient_authorized(validated.authorize_for_test(), &SYNTHETIC_VAULT_SEED)?;
    let finalized = verify_and_finalize(&fixture.proven_pczt, &request, review_hash, &response)
        .context("independently apply signatures to original proven PCZT")?;

    let account_wire = Message::AccountExport(account.clone()).encode()?;
    let request_message = Message::SigningRequest(request.clone());
    let request_wire = request_message.encode()?;
    let response_wire = Message::SigningResponse(response.clone()).encode()?;
    let review_wire = serde_json::to_vec_pretty(&review)?;
    let mut encoder = UrFragmentEncoder::new(&request_message, FRAGMENT_DATA_BYTES)?;
    let frames = (0..encoder.fragment_count())
        .map(|_| encoder.next_fragment())
        .collect::<Result<Vec<_>, _>>()?;
    let frame_wire = serde_json::to_vec_pretty(&json!({
        "synthetic": true,
        "message": "SigningRequest",
        "maxFragmentDataBytes": FRAGMENT_DATA_BYTES,
        "cadenceMs": 250,
        "quietZoneModules": 4,
        "moduleScale": 4,
        "frames": frames,
    }))?;

    fs::create_dir(destination)?;
    let artifacts = [
        ("account-export.cbor", account_wire.as_slice()),
        ("request.cbor", request_wire.as_slice()),
        ("response.cbor", response_wire.as_slice()),
        ("review.json", review_wire.as_slice()),
        ("request-frames.json", frame_wire.as_slice()),
        (
            "multiple-recipient-request-frames.json",
            frame_wire.as_slice(),
        ),
        ("base.pczt", fixture.base_pczt.as_slice()),
        ("signer-view.pczt", fixture.signer_pczt.as_slice()),
        ("proven.pczt", fixture.proven_pczt.as_slice()),
        ("final.tx", finalized.bytes.as_slice()),
    ];
    let mut hashes = serde_json::Map::new();
    for (name, bytes) in artifacts {
        fs::write(destination.join(name), bytes)?;
        hashes.insert(
            name.to_owned(),
            json!({"bytes": bytes.len(), "sha256": hex::encode(sha256(bytes))}),
        );
    }
    let manifest = json!({
        "schema": "seal-mobile-multiple-recipient-native-vault-fixture-v2",
        "synthetic_only": true,
        "synthetic_seed_public": true,
        "source": "public BIP39 entropy-zero native vault account",
        "profile": "multiple_recipient_v1",
        "recipient_count": review.recipients.len(),
        "request_id": hex::encode(REQUEST_ID),
        "bindings": {
            "account_commitment": hex::encode(account.account_commitment.as_bytes()),
            "request_digest": hex::encode(request.request_digest.as_bytes()),
            "review_hash": hex::encode(review_hash.as_bytes()),
            "effect_hash": hex::encode(fixture.effect_hash),
            "final_txid": hex::encode(finalized.txid),
        },
        "verification": {
            "signer": "revalidates the exact immutable signer-view PCZT after authorization",
            "host": "applies the detached signature set to the exact original proven.pczt and extracts final.tx",
        },
        "physical_acceptance": "pending",
        "artifacts": hashes,
    });
    fs::write(
        destination.join("manifest.json"),
        serde_json::to_vec_pretty(&manifest)?,
    )?;
    Ok(())
}

/// Independently verifies a captured mobile response against one exact fixture.
pub fn verify_captured_response(fixture_directory: &Path, response_path: &Path) -> Result<()> {
    let Message::AccountExport(account) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::Account.as_str(),
        &fs::read(fixture_directory.join("account-export.cbor"))?,
    )?
    else {
        anyhow::bail!("fixture account export is invalid")
    };
    let Message::SigningRequest(request) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::SignRequest.as_str(),
        &fs::read(fixture_directory.join("request.cbor"))?,
    )?
    else {
        anyhow::bail!("fixture request is invalid")
    };
    let response_bytes = read_captured_response(response_path)?;
    let Message::SigningResponse(response) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::SignResponse.as_str(),
        &response_bytes,
    )?
    else {
        anyhow::bail!("captured message is not a signing response")
    };
    let context = AccountContext::from_ufvk(
        account.network,
        &account.canonical_ufvk,
        account.account_commitment,
    )?;
    let validated = validate_multiple_recipient_signing_request(
        MultipleRecipientPolicy::bounded(NetworkId::Testnet),
        &request,
        &context,
    )?;
    let finalized = verify_and_finalize(
        &fs::read(fixture_directory.join("proven.pczt"))?,
        &request,
        *validated.review_hash(),
        &response,
    )?;
    let manifest: serde_json::Value =
        serde_json::from_slice(&fs::read(fixture_directory.join("manifest.json"))?)?;
    ensure!(
        manifest["bindings"]["final_txid"] == hex::encode(finalized.txid),
        "captured response final txid differs from fixture manifest"
    );
    println!(
        "Verified captured multiple-recipient response against original proven PCZT; txid={}",
        hex::encode(finalized.txid)
    );
    Ok(())
}

/// Verifies a captured response against the immutable request QR cycle and the
/// original-derived signed/proven PCZTs persisted by the synthetic companion
/// checkpoint. This path does not claim that either checkpoint PCZT is a
/// byte-identical retained copy of the raw original.
pub fn verify_dynamic_captured_response(
    account_path: &Path,
    request_frames_path: &Path,
    proof_pczt_batch_path: &Path,
    signature_pczt_batch_path: &Path,
    response_path: &Path,
) -> Result<serde_json::Value> {
    let account_bytes = read_bounded(account_path, MAX_ACCOUNT_EXPORT_BYTES, "account export")?;
    let Message::AccountExport(account) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::Account.as_str(),
        &account_bytes,
    )?
    else {
        anyhow::bail!("captured account export is invalid")
    };
    let request_bytes = read_bounded(
        request_frames_path,
        MAX_REQUEST_ENVELOPE_BYTES,
        "request envelope",
    )?;
    let envelope: serde_json::Value = serde_json::from_slice(&request_bytes)?;
    let object = envelope
        .as_object()
        .context("captured request envelope is invalid")?;
    let expected = BTreeSet::from(["frames", "namespace", "profile", "schema", "syntheticOnly"]);
    ensure!(
        object.keys().map(String::as_str).collect::<BTreeSet<_>>() == expected,
        "captured request envelope fields are invalid"
    );
    ensure!(
        envelope["schema"] == "vizor.offline-multiple-recipient-request.v1"
            && envelope["syntheticOnly"] == true
            && envelope["profile"] == PROFILE,
        "captured request envelope binding is invalid"
    );
    let namespace = envelope["namespace"]
        .as_str()
        .context("captured request namespace is invalid")?;
    ensure!(
        namespace.len() == 16
            && namespace
                .bytes()
                .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte)),
        "captured request namespace is invalid"
    );
    let frames = envelope["frames"]
        .as_array()
        .context("captured request frames are missing")?;
    ensure!(
        (1..=128).contains(&frames.len()),
        "captured request frame count is invalid"
    );
    let mut reassembler = UrReassembler::new_for(vault_protocol::UrMessageType::SignRequest);
    let mut request_message = None;
    for (index, frame) in frames.iter().enumerate() {
        let frame = frame
            .as_str()
            .context("captured request frame is invalid")?;
        ensure!(frame.len() <= 4096, "captured request frame is oversized");
        if let ReceiveStatus::Complete(message) = reassembler.receive(frame, Duration::ZERO)? {
            ensure!(
                index + 1 == frames.len(),
                "captured request has trailing frames"
            );
            request_message = Some(message);
        }
    }
    let Some(Message::SigningRequest(request)) = request_message else {
        anyhow::bail!("captured request is incomplete or has the wrong message kind")
    };
    let response_bytes = read_captured_response(response_path)?;
    let Message::SigningResponse(response) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::SignResponse.as_str(),
        &response_bytes,
    )?
    else {
        anyhow::bail!("captured message is not a signing response")
    };
    let context = AccountContext::from_ufvk(
        account.network,
        &account.canonical_ufvk,
        account.account_commitment,
    )?;
    let validated = validate_multiple_recipient_signing_request(
        MultipleRecipientPolicy::bounded(NetworkId::Testnet),
        &request,
        &context,
    )?;
    let review = validated.review().clone();
    let proof_batch = read_bounded(
        proof_pczt_batch_path,
        MAX_PCZT_BATCH_BYTES,
        "proof PCZT batch",
    )?;
    let signature_batch = read_bounded(
        signature_pczt_batch_path,
        MAX_PCZT_BATCH_BYTES,
        "signature PCZT batch",
    )?;
    let proof = decode_single_pczt_batch(&proof_batch, "proof")?;
    let signature = decode_single_pczt_batch(&signature_batch, "signature")?;
    let finalized = verify_dynamic_checkpoint(
        &request,
        &response,
        validated.required_signatures(),
        *validated.effect_hash(),
        *validated.review_hash(),
        proof,
        signature,
    )?;
    Ok(json!({
        "schema": "vault.multiple-recipient-captured-response-verification.v1",
        "profile": PROFILE,
        "recipientCount": review.recipients.len(),
        "recipientTotalZat": review.recipient_total_zat,
        "feeZat": review.fee_zat,
        "totalDebitZat": review.total_debit_zat,
        "requestDigest": hex::encode(request.request_digest.as_bytes()),
        "reviewHash": hex::encode(validated.review_hash().as_bytes()),
        "effectHash": hex::encode(validated.effect_hash()),
        "signatureCount": response.signatures.len(),
        "immutableRequestBound": true,
        "signedCheckpointBound": true,
        "provenCheckpointBound": true,
        "rawOriginalPersisted": false,
        "txid": hex::encode(finalized.txid.iter().rev().copied().collect::<Vec<_>>()),
        "nativeTxid": hex::encode(finalized.txid),
    }))
}

pub(crate) fn verify_dynamic_checkpoint(
    request: &SigningRequest,
    response: &SigningResponse,
    required_signatures: &[vault_core::SignatureLocation],
    expected_effect: [u8; 32],
    expected_review_hash: vault_protocol::ReviewHash,
    proof_bytes: &[u8],
    signature_bytes: &[u8],
) -> Result<crate::finalization::FinalizedTransaction> {
    response.verify_binding(request, expected_review_hash)?;

    let request_pczt = Pczt::parse(request.pczt())
        .map_err(|error| anyhow::anyhow!("immutable request PCZT is invalid: {error:?}"))?;
    let request_signatures = pczt_signature_map(&request_pczt);
    let missing = missing_signature_locations(&request_pczt);
    let required = required_signatures
        .iter()
        .map(|location| protocol_location(location.pool, location.action_index))
        .collect::<Result<BTreeSet<_>>>()?;
    ensure!(
        missing == required,
        "immutable request missing-signature set differs from the validated profile"
    );
    let response_signatures = response_signature_map(response)?;
    ensure!(
        response_signatures.keys().copied().collect::<BTreeSet<_>>() == missing,
        "response signature locations do not exactly match the immutable request"
    );

    let mut expected_signatures = request_signatures;
    for (location, signature) in response_signatures {
        ensure!(
            expected_signatures.insert(location, signature).is_none(),
            "response replaces an immutable request preauthorization"
        );
    }

    let proof = Pczt::parse(proof_bytes)
        .map_err(|error| anyhow::anyhow!("checkpoint proof PCZT is invalid: {error:?}"))?;
    let signature = Pczt::parse(signature_bytes)
        .map_err(|error| anyhow::anyhow!("checkpoint signature PCZT is invalid: {error:?}"))?;
    ensure!(
        pczt_signature_map(&proof) == expected_signatures,
        "checkpoint proof PCZT signature map differs from request plus response"
    );
    ensure!(
        pczt_signature_map(&signature) == expected_signatures,
        "checkpoint signature PCZT signature map differs from request plus response"
    );
    ensure!(
        recreate_immutable_request(proof.clone(), &missing)? == request.pczt(),
        "checkpoint proof PCZT does not reproduce the immutable request"
    );
    ensure!(
        recreate_immutable_request(signature.clone(), &missing)? == request.pczt(),
        "checkpoint signature PCZT does not reproduce the immutable request"
    );

    let proof_effect = *crate::fixture::txid_from_io_finalized_pczt(proof.clone())?.as_ref();
    let signature_effect =
        *crate::fixture::txid_from_io_finalized_pczt(signature.clone())?.as_ref();
    ensure!(
        proof_effect == expected_effect && signature_effect == expected_effect,
        "checkpoint PCZT effects differ from the immutable request"
    );

    let combined = Combiner::new(vec![proof, signature])
        .combine()
        .map_err(|error| anyhow::anyhow!("combine checkpoint PCZTs: {error:?}"))?;
    let combined_effect = *crate::fixture::txid_from_io_finalized_pczt(combined.clone())?.as_ref();
    ensure!(
        combined_effect == expected_effect,
        "combined checkpoint effect differs from the immutable request"
    );
    let finalized = SpendFinalizer::new(combined)
        .finalize_spends()
        .map_err(|error| anyhow::anyhow!("finalize checkpoint spends: {error:?}"))?;
    let transaction = TransactionExtractor::new(finalized)
        .extract()
        .map_err(|error| anyhow::anyhow!("verify checkpoint proof/signatures: {error:?}"))?;
    let txid = *transaction.txid().as_ref();
    ensure!(
        txid == expected_effect,
        "checkpoint transaction ID differs from the immutable request effect"
    );
    let mut bytes = Vec::new();
    transaction.write(&mut bytes)?;
    Ok(crate::finalization::FinalizedTransaction {
        bytes,
        txid,
        effect_hash: expected_effect,
    })
}

fn protocol_location(pool: PoolId, action_index: u32) -> Result<SignatureLocation> {
    let pool = match pool {
        PoolId::Orchard => PoolId::Orchard as u8,
        PoolId::Ironwood => PoolId::Ironwood as u8,
        PoolId::Transparent | PoolId::Sapling => {
            anyhow::bail!("unsupported response signature pool")
        }
    };
    Ok((
        pool,
        usize::try_from(action_index).context("signature action index")?,
    ))
}

fn response_signature_map(response: &SigningResponse) -> Result<SignatureMap> {
    let mut signatures = SignatureMap::new();
    for signature in &response.signatures {
        let location = protocol_location(signature.pool, signature.action_index)?;
        ensure!(
            signatures.insert(location, signature.signature).is_none(),
            "response contains a duplicate signature location"
        );
    }
    Ok(signatures)
}

fn pczt_signature_map(pczt: &Pczt) -> SignatureMap {
    extract_orchard_spend_auth_signatures(pczt)
        .into_iter()
        .map(|signature| {
            let pool = match signature.value_pool() {
                orchard::ValuePool::Orchard => PoolId::Orchard as u8,
                orchard::ValuePool::Ironwood => PoolId::Ironwood as u8,
            };
            ((pool, signature.action_index()), *signature.signature())
        })
        .collect()
}

fn missing_signature_locations(pczt: &Pczt) -> BTreeSet<SignatureLocation> {
    let orchard = pczt
        .orchard()
        .actions()
        .iter()
        .enumerate()
        .filter(|(_, action)| action.spend().spend_auth_sig().is_none())
        .map(|(index, _)| (PoolId::Orchard as u8, index));
    let ironwood = pczt
        .ironwood()
        .actions()
        .iter()
        .enumerate()
        .filter(|(_, action)| action.spend().spend_auth_sig().is_none())
        .map(|(index, _)| (PoolId::Ironwood as u8, index));
    orchard.chain(ironwood).collect()
}

fn recreate_immutable_request(
    pczt: Pczt,
    response_locations: &BTreeSet<SignatureLocation>,
) -> Result<Vec<u8>> {
    let orchard = response_locations
        .iter()
        .filter(|(pool, _)| *pool == PoolId::Orchard as u8)
        .map(|(_, index)| *index)
        .collect::<Vec<_>>();
    let ironwood = response_locations
        .iter()
        .filter(|(pool, _)| *pool == PoolId::Ironwood as u8)
        .map(|(_, index)| *index)
        .collect::<Vec<_>>();
    let unsigned = Redactor::new(pczt)
        .redact_orchard_with(|mut bundle| {
            for index in orchard {
                bundle.redact_action(index, |mut action| action.clear_spend_auth_sig());
            }
        })
        .redact_ironwood_with(|mut bundle| {
            for index in ironwood {
                bundle.redact_action(index, |mut action| action.clear_spend_auth_sig());
            }
        })
        .finish();
    compact_signer_view(unsigned)
}

fn compact_signer_view(original: Pczt) -> Result<Vec<u8>> {
    use zcash_client_backend::data_api::wallet::{SignerView, redact_pczt_for_signer};

    let view = redact_pczt_for_signer(&original, SignerView::Compact);
    let view = Redactor::new(view)
        .redact_global_with(|mut global| {
            global.redact_proprietary(VIZOR_OWNER_KEY);
        })
        .finish();
    ensure!(
        view.global().proprietary().is_empty()
            && view
                .transparent()
                .inputs()
                .iter()
                .all(|input| input.proprietary().is_empty())
            && view
                .transparent()
                .outputs()
                .iter()
                .all(|output| output.proprietary().is_empty())
            && view
                .sapling()
                .spends()
                .iter()
                .all(|spend| spend.proprietary().is_empty())
            && view
                .sapling()
                .outputs()
                .iter()
                .all(|output| output.proprietary().is_empty())
            && view
                .orchard()
                .actions()
                .iter()
                .chain(view.ironwood().actions())
                .all(|action| {
                    action.spend().proprietary().is_empty()
                        && action.output().proprietary().is_empty()
                }),
        "checkpoint signer view retained proprietary fields"
    );
    view.serialize()
        .map_err(|error| anyhow::anyhow!("serialize checkpoint signer view: {error:?}"))
}

fn decode_single_pczt_batch<'a>(batch: &'a [u8], label: &str) -> Result<&'a [u8]> {
    ensure!(
        batch.get(..4) == Some(b"VLB1"),
        "captured {label} batch is invalid"
    );
    ensure!(batch.len() >= 12, "captured {label} batch is truncated");
    let count = u32::from_le_bytes(batch[4..8].try_into().expect("four bytes"));
    let length = u32::from_le_bytes(batch[8..12].try_into().expect("four bytes")) as usize;
    ensure!(
        count == 1 && 12usize.checked_add(length) == Some(batch.len()),
        "multiple-recipient {label} batch must contain exactly one PCZT"
    );
    Ok(&batch[12..])
}

fn read_bounded(path: &Path, maximum: usize, label: &str) -> Result<Vec<u8>> {
    let mut bytes = Vec::with_capacity(maximum.saturating_add(1));
    File::open(path)?
        .take(maximum as u64 + 1)
        .read_to_end(&mut bytes)?;
    ensure!(bytes.len() <= maximum, "captured {label} is oversized");
    Ok(bytes)
}
