use std::{fs, io::Cursor, path::PathBuf};

use anyhow::{Context, Result, ensure};
use pczt::Pczt;
use serde_json::{Map, Value, json};
use sha2::{Digest, Sha256};
use vault_core::{
    AccountContext, Policy,
    linked_tex::validate_linked_tex_request,
    native_vault::{VaultDraft, WORD_COUNT},
};
use vault_protocol::{LinkedTexRequest, LinkedTexResponse, Message, NetworkId};
use vault_test_host::{fixture::effect_hash, linked_tex_fixture::verify_and_finalize_linked_tex};

macro_rules! fixture_bytes {
    ($name:literal) => {
        include_bytes!(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../vault-mobile/test-fixtures/linked-tex-native-vault/",
            $name
        ))
        .as_slice()
    };
}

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

    // Restore the exact public BIP39 entropy-zero material through the current
    // native-vault API. The final word carries the entropy-zero checksum.
    let mut words = [0; WORD_COUNT];
    words[23] = 102;
    let material = VaultDraft::restore_for_network(&words, NetworkId::Testnet)
        .map_err(|error| anyhow::anyhow!("restore public linked-TEX vault: {error:?}"))?
        .complete_restore()
        .map_err(|error| anyhow::anyhow!("complete public linked-TEX vault: {error:?}"))?;
    let account = material
        .account_export()
        .map_err(|error| anyhow::anyhow!("derive public linked-TEX account: {error:?}"))?;
    let extension = material
        .tex_account_extension()
        .map_err(|error| anyhow::anyhow!("derive public linked-TEX extension: {error:?}"))?;
    ensure!(
        hex::encode(account.account_commitment.as_bytes())
            == "275e8f875703f3e575376f44233cff14d7feb0e4f9ec18838b0587a2c4129d44",
        "public linked-TEX account identity changed"
    );

    // Kind-7 request and response have no removed capability slot, so the
    // current codec can recover their immutable PCZTs, request IDs, and
    // signatures without an old account/TEX decoder. Rebuild only the outer
    // binding that depends on the capability-free TEX context commitment.
    let Message::LinkedTexRequest(original_request) =
        Message::decode(fixture_bytes!("request.cbor"))?
    else {
        anyhow::bail!("frozen linked-TEX request has the wrong message kind");
    };
    let Message::LinkedTexResponse(original_response) =
        Message::decode(fixture_bytes!("response.cbor"))?
    else {
        anyhow::bail!("frozen linked-TEX response has the wrong message kind");
    };
    original_response.verify_binding(&original_request)?;
    ensure!(
        original_request.account_commitment == account.account_commitment,
        "frozen request differs from the public linked-TEX account"
    );
    let request = Box::new(LinkedTexRequest::new(
        original_request.request_id,
        original_request.network,
        account.account_commitment,
        extension.tex_context_commitment,
        original_request.expiry_height,
        original_request.original_tex_address.clone(),
        original_request.recipient_p2pkh_hash,
        original_request.funding.clone(),
        original_request.payment.clone(),
    )?);
    let response = Box::new(LinkedTexResponse::new(
        &request,
        original_response.funding.clone(),
        original_response.payment.clone(),
    )?);
    let request_message = Message::LinkedTexRequest(request.clone());
    let response_message = Message::LinkedTexResponse(response.clone());
    let request_bytes = request_message.encode()?;
    let response_bytes = response_message.encode()?;
    ensure!(
        request.tex_context_commitment == extension.tex_context_commitment,
        "rebuilt request differs from the public linked-TEX extension"
    );
    ensure!(
        request.funding.pczt() == fixture_bytes!("funding-base.pczt")
            && request.funding.pczt() == fixture_bytes!("funding-signer.pczt"),
        "frozen funding PCZT differs from its request"
    );
    ensure!(
        request.payment.pczt() == fixture_bytes!("payment-base.pczt")
            && request.payment.pczt() == fixture_bytes!("payment-signer.pczt"),
        "frozen payment PCZT differs from its request"
    );

    let context = AccountContext::from_ufvk(
        account.network,
        &account.canonical_ufvk,
        account.account_commitment,
    )?;
    let validated = validate_linked_tex_request(
        Policy::nu6_3(NetworkId::Testnet),
        &request,
        &extension,
        &context,
    )?;
    let review = validated.review().clone();
    response.verify_binding(&request)?;

    for (name, bytes, expected) in [
        (
            "funding-base.pczt",
            fixture_bytes!("funding-base.pczt"),
            request.funding.effect_hash.as_bytes(),
        ),
        (
            "funding-proven.pczt",
            fixture_bytes!("funding-proven.pczt"),
            request.funding.effect_hash.as_bytes(),
        ),
        (
            "payment-base.pczt",
            fixture_bytes!("payment-base.pczt"),
            request.payment.effect_hash.as_bytes(),
        ),
        (
            "payment-proven.pczt",
            fixture_bytes!("payment-proven.pczt"),
            request.payment.effect_hash.as_bytes(),
        ),
    ] {
        Pczt::parse(bytes).map_err(|error| anyhow::anyhow!("parse {name}: {error:?}"))?;
        ensure!(effect_hash(bytes)? == *expected, "{name} effect changed");
    }

    let (funding_final, payment_final) =
        verify_and_finalize_linked_tex(fixture_bytes!("funding-proven.pczt"), &request, &response)?;
    ensure_frozen_final(
        "funding-final.tx",
        fixture_bytes!("funding-final.tx"),
        funding_final.txid,
    )?;
    ensure_frozen_final(
        "payment-final.tx",
        fixture_bytes!("payment-final.tx"),
        payment_final.txid,
    )?;

    let artifacts = [
        (
            "account-export.cbor",
            Message::AccountExport(account).encode()?,
        ),
        (
            "tex-account-extension.cbor",
            Message::TexAccountExtension(extension).encode()?,
        ),
        (
            "funding-base.pczt",
            fixture_bytes!("funding-base.pczt").to_vec(),
        ),
        (
            "funding-signer.pczt",
            fixture_bytes!("funding-signer.pczt").to_vec(),
        ),
        (
            "funding-proven.pczt",
            fixture_bytes!("funding-proven.pczt").to_vec(),
        ),
        (
            "funding-final.tx",
            fixture_bytes!("funding-final.tx").to_vec(),
        ),
        (
            "payment-base.pczt",
            fixture_bytes!("payment-base.pczt").to_vec(),
        ),
        (
            "payment-signer.pczt",
            fixture_bytes!("payment-signer.pczt").to_vec(),
        ),
        (
            "payment-proven.pczt",
            fixture_bytes!("payment-proven.pczt").to_vec(),
        ),
        (
            "payment-final.tx",
            fixture_bytes!("payment-final.tx").to_vec(),
        ),
        ("request.cbor", request_bytes),
        ("response.cbor", response_bytes),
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
        "schema": "haze-mobile-linked-tex-native-vault-fixture-v1",
        "synthetic_only": true,
        "synthetic_seed_public": true,
        "source": "public BIP39 entropy-zero native vault account",
        "profile": "linked_tex_v1",
        "physical_acceptance": "pending",
        "review_provenance": "core linked-TEX validator output; not a captured native app envelope",
        "request_ids": {
            "funding": hex::encode(request.funding.request_id.as_bytes()),
            "payment": hex::encode(request.payment.request_id.as_bytes()),
            "linked": hex::encode(request.request_id.as_bytes()),
        },
        "bindings": {
            "account_commitment": hex::encode(request.account_commitment.as_bytes()),
            "tex_context_commitment": hex::encode(request.tex_context_commitment.as_bytes()),
            "linked_digest": hex::encode(request.linked_digest.as_bytes()),
            "funding_effect_hash": hex::encode(request.funding.effect_hash.as_bytes()),
            "funding_final_txid": hex::encode(funding_final.txid),
            "payment_effect_hash": hex::encode(request.payment.effect_hash.as_bytes()),
            "payment_final_txid": hex::encode(payment_final.txid),
            "review_hash": hex::encode(request.funding.review_hash.as_bytes()),
        },
        "contract_reconciliation": {
            "source_commit": "6a9b768",
            "changed": [
                "account-export.cbor",
                "tex-account-extension.cbor",
                "request.cbor",
                "response.cbor",
                "request-frames.json",
                "manifest.json",
            ],
            "preserved": "all original/base/signer/proven PCZTs, final transactions, request IDs, review, effect hashes and detached signatures",
            "capability_removal": "current typed SDK re-derives the capability-free ordinary account export and TEX extension from the exact public native-vault material",
            "binding_rebuild": "current unchanged kind-7 codecs recover the original request and response; only the outer TEX-context-dependent request, response and UR bindings are rebuilt",
            "core_review": "current LinkedTexReview without presentation-only address",
            "verification": "current core full validation plus both original-PCZT signature verification and exact original effect transaction IDs",
        },
        "verification": {
            "signer": "revalidates the complete linked funding and payment pair and verifies the preserved response binding",
            "funding_host": "verifies the preserved proof and detached Ironwood signature and extracts the exact effect transaction",
            "payment_host": "verifies the detached DER ECDSA signature and cryptographically extracts the exact child transaction",
        },
        "artifacts": descriptors,
    });
    fs::write(
        destination.join("manifest.json"),
        serde_json::to_vec_pretty(&manifest)?,
    )?;
    Ok(())
}

fn descriptor(bytes: &[u8]) -> Value {
    json!({"bytes": bytes.len(), "sha256": hex::encode(Sha256::digest(bytes))})
}

fn ensure_frozen_final(name: &str, bytes: &[u8], expected_txid: [u8; 32]) -> Result<()> {
    let mut cursor = Cursor::new(bytes);
    let transaction = zcash_primitives::transaction::Transaction::read(
        &mut cursor,
        zcash_protocol::consensus::BranchId::Nu6_3,
    )?;
    ensure!(
        cursor.position() == bytes.len() as u64,
        "{name} has trailing bytes"
    );
    ensure!(
        transaction.txid().as_ref() == &expected_txid,
        "{name} transaction ID changed"
    );
    Ok(())
}
