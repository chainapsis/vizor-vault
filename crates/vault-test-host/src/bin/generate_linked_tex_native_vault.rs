use std::{fs, path::PathBuf};

use anyhow::{Context, Result, ensure};
use pczt::{Pczt, roles::updater::Updater};
use serde_json::{Map, Value, json};
use sha2::{Digest, Sha256};
use vault_core::{
    Policy,
    linked_tex::{sign_linked_tex_authorized, validate_linked_tex_request},
};
use vault_protocol::{AccountExport, Message, NetworkId, SeedFingerprint};
use vault_test_host::{
    fixture::prove_pczt,
    linked_tex_fixture::{build_linked_tex_request_for_network, verify_and_finalize_linked_tex},
};
use zcash_keys::keys::UnifiedSpendingKey;
use zcash_protocol::consensus::Network;
use zip32::AccountId;

fn main() -> Result<()> {
    let mut args = std::env::args_os().skip(1);
    let destination = args
        .next()
        .map(PathBuf::from)
        .context("usage: generate_linked_tex_native_vault <fresh-destination>")?;
    ensure!(
        args.next().is_none(),
        "usage: generate_linked_tex_native_vault <fresh-destination>"
    );
    ensure!(!destination.exists(), "destination already exists");

    let built = build_linked_tex_request_for_network(NetworkId::Testnet)?;
    let validated = validate_linked_tex_request(
        Policy::nu6_3(NetworkId::Testnet),
        &built.request,
        &built.extension,
        &built.account,
    )?;
    let review = validated.review().clone();
    let response = sign_linked_tex_authorized(validated.authorize_for_test(), &built.seed)?;
    response.verify_binding(&built.request)?;

    let account = account_export(&built.seed)?;
    ensure!(
        account.account_commitment == built.request.account_commitment,
        "linked account commitment differs"
    );
    let funding_proven = prove_pczt(built.request.funding.pczt())?;
    let payment_proven = Updater::new(
        Pczt::parse(built.request.payment.pczt())
            .map_err(|error| anyhow::anyhow!("parse payment PCZT for preimage: {error:?}"))?,
    )
    .update_transparent_with(|mut bundle| {
        bundle.update_input_with(0, |mut input| {
            input.set_hash160_preimage(built.request.funding.ephemeral_pubkey.to_vec());
            Ok(())
        })
    })
    .map_err(|error| anyhow::anyhow!("install payment preimage: {error:?}"))?
    .finish()
    .serialize()
    .map_err(|error| anyhow::anyhow!("serialize payment PCZT: {error:?}"))?;
    let (funding_final, payment_final) =
        verify_and_finalize_linked_tex(&funding_proven, &built.request, &response)?;

    let request_message = Message::LinkedTexRequest(Box::new(built.request.clone()));
    let response_message = Message::LinkedTexResponse(Box::new(response));
    let artifacts = [
        (
            "account-export.cbor",
            Message::AccountExport(account).encode()?,
        ),
        (
            "tex-account-extension.cbor",
            Message::TexAccountExtension(built.extension).encode()?,
        ),
        ("funding-base.pczt", built.request.funding.pczt().to_vec()),
        ("funding-signer.pczt", built.request.funding.pczt().to_vec()),
        ("funding-proven.pczt", funding_proven),
        ("funding-final.tx", funding_final.bytes),
        ("payment-base.pczt", built.request.payment.pczt().to_vec()),
        ("payment-signer.pczt", built.request.payment.pczt().to_vec()),
        ("payment-proven.pczt", payment_proven),
        ("payment-final.tx", payment_final.bytes),
        ("request.cbor", request_message.encode()?),
        ("response.cbor", response_message.encode()?),
        ("review.json", serde_json::to_vec_pretty(&review)?),
        (
            "request-frames.json",
            serde_json::to_vec_pretty(&json!({
                "synthetic": true,
                "message": "LinkedTexRequest",
                "frames": vault_protocol::encode_ur_fragments(&request_message)?,
            }))?,
        ),
    ];
    fs::create_dir(&destination)?;
    let mut descriptors = Map::new();
    for (name, bytes) in artifacts {
        descriptors.insert(name.to_owned(), descriptor(&bytes));
        fs::write(destination.join(name), bytes)?;
    }
    let manifest = json!({
        "schema": "vizor.linked-tex-native-vault.current.v1",
        "synthetic_only": true,
        "source": "public synthetic linked-TEX host builder",
        "network": "testnet",
        "bindings": {
            "account_commitment": hex::encode(built.request.account_commitment.as_bytes()),
            "tex_context_commitment": hex::encode(built.request.tex_context_commitment.as_bytes()),
            "linked_digest": hex::encode(built.request.linked_digest.as_bytes()),
            "funding_effect_hash": hex::encode(built.request.funding.effect_hash.as_bytes()),
            "payment_effect_hash": hex::encode(built.request.payment.effect_hash.as_bytes()),
        },
        "verification": {
            "fresh_signatures": true,
            "funding_proof_and_extraction": true,
            "payment_preimage_signature_and_extraction": true,
        },
        "artifacts": descriptors,
    });
    fs::write(
        destination.join("manifest.json"),
        serde_json::to_vec_pretty(&manifest)?,
    )?;
    Ok(())
}

fn account_export(seed: &[u8]) -> Result<AccountExport> {
    let full = UnifiedSpendingKey::from_seed(&Network::TestNetwork, seed, AccountId::ZERO)
        .map_err(|error| anyhow::anyhow!("derive linked account: {error:?}"))?
        .to_unified_full_viewing_key();
    let canonical_ufvk = full.encode(&Network::TestNetwork);
    let fingerprint =
        zip32::fingerprint::SeedFingerprint::from_seed(seed).context("linked seed fingerprint")?;
    Ok(AccountExport::new(
        NetworkId::Testnet,
        0,
        SeedFingerprint::new(fingerprint.to_bytes()),
        canonical_ufvk,
    )?)
}

fn descriptor(bytes: &[u8]) -> Value {
    json!({"bytes": bytes.len(), "sha256": hex::encode(Sha256::digest(bytes))})
}
