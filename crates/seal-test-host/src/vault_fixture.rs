//! Separate public BIP39-vault vector; the original reference remains frozen.

use std::{fs, path::Path};

use anyhow::Result;
use serde_json::json;

use crate::{
    fixture::{build_vault_fixture, sha256},
    signed_fixture::sign_vault_fixture,
};

pub fn write_fixture(destination: &Path) -> Result<()> {
    let fixture = build_vault_fixture()?;
    let signed = sign_vault_fixture(&fixture)?;
    let artifacts = [
        ("account-export.cbor", signed.account_wire),
        ("request.cbor", signed.request_wire),
        ("response.cbor", signed.response_wire),
        ("base.pczt", fixture.base_pczt),
        ("proven.pczt", fixture.proven_pczt),
        ("review.json", serde_json::to_vec_pretty(&signed.review)?),
        ("transaction.bin", signed.finalized.bytes),
    ];
    fs::create_dir_all(destination)?;
    let mut hashes = serde_json::Map::new();
    for (name, bytes) in artifacts {
        hashes.insert(name.into(), json!(hex::encode(sha256(&bytes))));
        fs::write(destination.join(name), bytes)?;
    }
    let manifest = json!({
        "schema_version": 1,
        "synthetic_only": true,
        "recovery_profile": "bip39-english-24-empty-passphrase",
        "entropy_hex": "00".repeat(32),
        "account_index": 0,
        "network": "testnet",
        "account_commitment": hex::encode(signed.account_export.account_commitment.as_bytes()),
        "seed_fingerprint": hex::encode(signed.account_export.seed_fingerprint.as_bytes()),
        "request_digest": hex::encode(signed.request.request_digest.as_bytes()),
        "review_hash": hex::encode(signed.response.review_hash.as_bytes()),
        "effect_hash": hex::encode(fixture.effect_hash),
        "files": hashes,
    });
    fs::write(
        destination.join("manifest.json"),
        serde_json::to_vec_pretty(&manifest)?,
    )?;
    println!("Public BIP39 vault fixture generated and independently finalized.");
    Ok(())
}
