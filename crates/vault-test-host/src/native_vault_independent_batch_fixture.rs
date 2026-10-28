//! Reproducible complete-batch evidence for the public entropy-zero native vault.

use std::{fs, path::Path};

use anyhow::{Result, ensure};
use serde_json::json;
use vault_core::AccountContext;
use vault_protocol::{Message, UrFragmentEncoder};

use crate::{
    fixture::{SYNTHETIC_VAULT_SEED, sha256},
    independent_batch_fixture::{
        sign_independent_batch_fixture_for_seed, verify_and_finalize_independent_batch,
    },
    read_captured_response,
};

const FRAGMENT_DATA_BYTES: usize = 250;

/// Writes a fresh public-only fixture and refuses to replace an existing path.
pub fn write_public_native_vault_batch_fixture(destination: &Path) -> Result<()> {
    ensure!(!destination.exists(), "destination already exists");
    let signed = sign_independent_batch_fixture_for_seed(&SYNTHETIC_VAULT_SEED, true)?;
    let originals = signed
        .fixtures
        .iter()
        .map(|fixture| fixture.proven_pczt.as_slice())
        .collect::<Vec<_>>();
    let finalized = verify_and_finalize_independent_batch(
        &originals,
        &signed.request,
        &signed.response,
        &signed.fixtures[0].account_ufvk,
    )
    .map_err(|error| anyhow::anyhow!("verify native-vault batch: {error}"))?;
    let request_message = Message::IndependentBatchRequest(signed.request.clone());
    let mut encoder = UrFragmentEncoder::new(&request_message, FRAGMENT_DATA_BYTES)?;
    let frames = (0..encoder.fragment_count())
        .map(|_| encoder.next_fragment())
        .collect::<Result<Vec<_>, _>>()?;
    let review = vault_core::independent_batch::validate_independent_batch_request(
        vault_core::independent_batch::IndependentBatchPolicy::bounded(
            vault_protocol::NetworkId::Testnet,
        ),
        &signed.request,
        &vault_core::AccountContext::from_ufvk(
            signed.account_export.network,
            &signed.account_export.canonical_ufvk,
            signed.account_export.account_commitment,
        )?,
    )?;

    fs::create_dir(destination)?;
    let request_frames = serde_json::to_vec_pretty(&json!({
        "synthetic": true,
        "message": "IndependentBatchRequest",
        "maxFragmentDataBytes": FRAGMENT_DATA_BYTES,
        "cadenceMs": 250,
        "quietZoneModules": 4,
        "moduleScale": 4,
        "frames": frames,
    }))?;
    let review_json = serde_json::to_vec_pretty(review.review())?;
    let artifacts = [
        (
            "account-export.cbor".to_owned(),
            signed.account_wire.clone(),
        ),
        ("request.cbor".to_owned(), signed.request_wire.clone()),
        ("response.cbor".to_owned(), signed.response_wire.clone()),
        ("review.json".to_owned(), review_json),
        ("request-frames.json".to_owned(), request_frames),
    ];
    let mut hashes = serde_json::Map::new();
    for (name, bytes) in &artifacts {
        fs::write(destination.join(name), bytes)?;
        hashes.insert(
            name.clone(),
            json!({"bytes": bytes.len(), "sha256": hex::encode(sha256(bytes))}),
        );
    }
    for (index, ((fixture, response_item), transaction)) in signed
        .fixtures
        .iter()
        .zip(&signed.response.items)
        .zip(&finalized)
        .enumerate()
    {
        for (suffix, bytes) in [
            ("base.pczt", fixture.base_pczt.as_slice()),
            ("signer.pczt", fixture.signer_pczt.as_slice()),
            ("proven.pczt", fixture.proven_pczt.as_slice()),
            ("final.tx", transaction.bytes.as_slice()),
        ] {
            let name = format!("item-{index}-{suffix}");
            fs::write(destination.join(&name), bytes)?;
            hashes.insert(
                name,
                json!({"bytes": bytes.len(), "sha256": hex::encode(sha256(bytes))}),
            );
        }
        ensure!(
            response_item.index == index as u32,
            "non-canonical response order"
        );
    }
    fs::write(
        destination.join("manifest.json"),
        serde_json::to_vec_pretty(&json!({
            "schema": "seal-mobile-independent-batch-native-vault-fixture-v1",
            "synthetic_only": true,
            "synthetic_seed_public": true,
            "source": "public BIP39 entropy-zero native vault account",
            "profile": "independent_transaction_batch_v1",
            "item_count": signed.request.items.len(),
            "batch_id": hex::encode(signed.request.batch_id.as_bytes()),
            "batch_digest": hex::encode(signed.request.batch_digest.as_bytes()),
            "review_hash": hex::encode(review.review_hash()),
            "response_bytes": signed.response_wire.len(),
            "verification": {
                "signer": "one protected seed retrieval signs the complete immutable ordered set",
                "host": "each detached signature set is applied to its exact original proven PCZT",
                "partial_response": "forbidden",
            },
            "physical_acceptance": "pending",
            "artifacts": hashes,
        }))?,
    )?;
    Ok(())
}

/// Independently verifies a captured complete response against every exact
/// original PCZT in the public fixture.
pub fn verify_captured_response(fixture_directory: &Path, response_path: &Path) -> Result<()> {
    let Message::AccountExport(account) =
        Message::decode_for_ur_type(vault_protocol::UrMessageType::Account.as_str(), &fs::read(fixture_directory.join("account-export.cbor"))?)?
    else {
        anyhow::bail!("fixture account export is invalid")
    };
    let Message::IndependentBatchRequest(request) =
        Message::decode_for_ur_type(vault_protocol::UrMessageType::BatchRequest.as_str(), &fs::read(fixture_directory.join("request.cbor"))?)?
    else {
        anyhow::bail!("fixture request is invalid")
    };
    let response_bytes = read_captured_response(response_path)?;
    let Message::IndependentBatchResponse(response) = Message::decode_for_ur_type(vault_protocol::UrMessageType::BatchResponse.as_str(), &response_bytes)? else {
        anyhow::bail!("captured message is not an independent batch response")
    };
    ensure!(
        request.items.len() == response.items.len() && (2..=4).contains(&request.items.len()),
        "captured batch is incomplete or outside the fixed item bound"
    );
    let context = AccountContext::from_ufvk(
        account.network,
        &account.canonical_ufvk,
        account.account_commitment,
    )?;
    let validated = vault_core::independent_batch::validate_independent_batch_request(
        vault_core::independent_batch::IndependentBatchPolicy::bounded(
            vault_protocol::NetworkId::Testnet,
        ),
        &request,
        &context,
    )?;
    let originals = (0..request.items.len())
        .map(|index| fs::read(fixture_directory.join(format!("item-{index}-proven.pczt"))))
        .collect::<std::io::Result<Vec<_>>>()?;
    let original_refs = originals.iter().map(Vec::as_slice).collect::<Vec<_>>();
    let finalized = verify_and_finalize_independent_batch(
        &original_refs,
        &request,
        &response,
        &account.canonical_ufvk,
    )
    .map_err(|error| anyhow::anyhow!("verify captured independent batch: {error}"))?;
    let manifest: serde_json::Value =
        serde_json::from_slice(&fs::read(fixture_directory.join("manifest.json"))?)?;
    ensure!(
        manifest["profile"] == "independent_transaction_batch_v1"
            && manifest["item_count"] == request.items.len()
            && manifest["batch_digest"] == hex::encode(request.batch_digest.as_bytes())
            && manifest["review_hash"] == hex::encode(validated.review_hash()),
        "captured response does not match the pinned fixture manifest"
    );
    println!(
        "Verified captured independent-batch response against {} original proven PCZTs; txids={}",
        finalized.len(),
        finalized
            .iter()
            .map(|transaction| hex::encode(transaction.txid))
            .collect::<Vec<_>>()
            .join(",")
    );
    Ok(())
}
