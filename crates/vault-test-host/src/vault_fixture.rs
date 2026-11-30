//! Separate public BIP39-vault vector; the original reference remains frozen.

use std::{fs, path::Path};

use anyhow::{Result, ensure};
use serde_json::json;
use vault_protocol::{Message, NetworkId, UrFragmentEncoder};

use crate::{
    fixture::{build_vault_fixture, build_vault_fixture_for_network, sha256},
    signed_fixture::{sign_vault_fixture, sign_vault_fixture_for_network},
};

const REQUEST_FRAGMENT_DATA_BYTES: usize = 250;
const CANONICAL_BASE_COMMIT: &str = "dbdafeb5419b0bbb1dc967c52db28bff3eb4e5e8";

fn network_label(network: NetworkId) -> &'static str {
    match network {
        NetworkId::Mainnet => "mainnet",
        NetworkId::Testnet => "testnet",
    }
}

fn source_commitment(bytes: &[u8]) -> serde_json::Value {
    json!({"bytes": bytes.len(), "sha256": hex::encode(sha256(bytes))})
}

fn generator_sources() -> serde_json::Value {
    json!({
        "fixture.rs": source_commitment(include_bytes!("fixture.rs")),
        "receive_fixture.rs": source_commitment(include_bytes!("receive_fixture.rs")),
        "signed_fixture.rs": source_commitment(include_bytes!("signed_fixture.rs")),
        "vault_fixture.rs": source_commitment(include_bytes!("vault_fixture.rs")),
        "Cargo.lock": source_commitment(include_bytes!("../../../Cargo.lock")),
    })
}

fn request_frames(request: &[u8]) -> Result<Vec<u8>> {
    let message = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::RoundRequest.as_str(),
        request,
    )?;
    ensure!(message.encode()? == request, "request is not canonical");
    let mut encoder = UrFragmentEncoder::new(&message, REQUEST_FRAGMENT_DATA_BYTES)?;
    let count = encoder.fragment_count();
    let frames = (0..count)
        .map(|_| encoder.next_fragment())
        .collect::<Result<Vec<_>, _>>()?;
    Ok(serde_json::to_vec_pretty(&json!({
        "synthetic": true,
        "message": "SigningRoundRequest",
        "maxFragmentDataBytes": REQUEST_FRAGMENT_DATA_BYTES,
        "cadenceMs": 250,
        "quietZoneModules": 4,
        "moduleScale": 4,
        "frames": frames,
    }))?)
}

fn file_entry(path: &str, bytes: &[u8]) -> serde_json::Value {
    json!({"path": path, "bytes": bytes.len(), "sha256": hex::encode(sha256(bytes))})
}

pub fn write_fixture(destination: &Path) -> Result<()> {
    let fixture = build_vault_fixture()?;
    let signed = sign_vault_fixture(&fixture)?;
    let artifacts = [
        ("account-export.cbor", signed.account_wire),
        ("request.cbor", signed.request_wire),
        ("response.cbor", signed.response_wire),
        ("base.pczt", fixture.base_pczt),
        ("proven.pczt", fixture.proven_pczt),
        (
            "review.json",
            crate::schema2_review::encode(&signed.review, signed.response.review_hash.as_bytes())?,
        ),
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

/// Writes a complete, versioned public vault fixture for one explicit network.
/// The historical Testnet fixture remains frozen under `fixtures/native-vault`.
pub fn write_network_fixture(destination: &Path, network: NetworkId) -> Result<()> {
    ensure!(
        network == NetworkId::Mainnet,
        "the versioned generator currently adds only the missing mainnet fixture"
    );
    ensure!(!destination.exists(), "destination already exists");
    let fixture = build_vault_fixture_for_network(network)?;
    let signed = sign_vault_fixture_for_network(&fixture, network)?;
    let review =
        crate::schema2_review::encode(&signed.review, signed.response.review_hash.as_bytes())?;
    let frames = request_frames(&signed.request_wire)?;
    let receive =
        crate::receive_fixture::fixture_for_network(network, &signed.account_wire, &review)?;
    let prefix = network_label(network);
    let artifacts = [
        (format!("{prefix}-account-export.cbor"), signed.account_wire),
        (format!("{prefix}-request.cbor"), signed.request_wire),
        (format!("{prefix}-request-frames.json"), frames),
        (format!("{prefix}-receive-addresses.json"), receive),
        (format!("{prefix}-response.cbor"), signed.response_wire),
        (format!("{prefix}-base.pczt"), fixture.base_pczt),
        (format!("{prefix}-proven.pczt"), fixture.proven_pczt),
        (format!("{prefix}-review.json"), review),
        (format!("{prefix}-transaction.bin"), signed.finalized.bytes),
    ];
    fs::create_dir_all(destination)?;
    let mut files = serde_json::Map::new();
    for (name, bytes) in &artifacts {
        files.insert(name.clone(), file_entry(name, bytes));
        fs::write(destination.join(name), bytes)?;
    }
    let manifest = json!({
        "schema": "seal.native-vault-network-fixture.v2",
        "synthetic_only": true,
        "recovery_profile": "bip39-english-24-empty-passphrase",
        "entropy_hex": "00".repeat(32),
        "account_index": 0,
        "network": prefix,
        "account_commitment": hex::encode(signed.account_export.account_commitment.as_bytes()),
        "seed_fingerprint": hex::encode(signed.account_export.seed_fingerprint.as_bytes()),
        "request_digest": hex::encode(signed.request.request_digest.as_bytes()),
        "review_hash": hex::encode(signed.response.review_hash.as_bytes()),
        "effect_hash": hex::encode(fixture.effect_hash),
        "canonical_base_commit": CANONICAL_BASE_COMMIT,
        "generator_sources": generator_sources(),
        "files": files,
    });
    fs::write(
        destination.join(format!("{prefix}-manifest.json")),
        serde_json::to_vec_pretty(&manifest)?,
    )?;
    println!("Public {prefix} BIP39 vault fixture generated and independently finalized.");
    Ok(())
}

pub fn write_historical_testnet_manifest(destination: &Path) -> Result<()> {
    ensure!(!destination.exists(), "destination already exists");
    let root = Path::new("fixtures/native-vault");
    let names = [
        "account-export.cbor",
        "request.cbor",
        "request-frames.json",
        "receive-addresses.json",
    ];
    let mut files = serde_json::Map::new();
    for name in names {
        let bytes = fs::read(root.join(name))?;
        files.insert(
            name.into(),
            file_entry(&format!("../../native-vault/{name}"), &bytes),
        );
    }
    fs::create_dir_all(destination)?;
    let manifest = json!({
        "schema": "seal.native-vault-network-fixture.v2",
        "synthetic_only": true,
        "network": "testnet",
        "historical_fixture": true,
        "historical_manifest": file_entry(
            "../../native-vault/manifest.json",
            &fs::read(root.join("manifest.json"))?,
        ),
        "files": files,
    });
    fs::write(
        destination.join("testnet-manifest.json"),
        serde_json::to_vec_pretty(&manifest)?,
    )?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use vault_protocol::{Message, NetworkId, ReviewHash};

    use super::request_frames;

    #[test]
    fn checked_in_mainnet_fixture_is_canonical_and_finalizes() {
        let account_bytes = include_bytes!(concat!(
            "../../../fixtures/native-vault-v2/mainnet/",
            "mainnet-account-export.cbor"
        ));
        let request_bytes = include_bytes!(concat!(
            "../../../fixtures/native-vault-v2/mainnet/",
            "mainnet-request.cbor"
        ));
        let response_bytes = include_bytes!(concat!(
            "../../../fixtures/native-vault-v2/mainnet/",
            "mainnet-response.cbor"
        ));
        let Message::AccountExport(account) = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::Account.as_str(),
            account_bytes,
        )
        .unwrap() else {
            panic!("expected account export");
        };
        let Message::SigningRoundRequest(round) = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::RoundRequest.as_str(),
            request_bytes,
        )
        .unwrap() else {
            panic!("expected signing request");
        };
        let Message::SigningRoundResponse(round_response) = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::RoundResponse.as_str(),
            response_bytes,
        )
        .unwrap() else {
            panic!("expected signing response");
        };
        let request = round.children()[0].request();
        let response = vault_protocol::SigningResponse::new(
            request.request_id,
            request.account_commitment,
            request.request_digest,
            ReviewHash::new(
                hex::decode(
                    serde_json::from_slice::<serde_json::Value>(include_bytes!(
                        "../../../fixtures/native-vault-v2/mainnet/mainnet-manifest.json"
                    ))
                    .unwrap()["review_hash"]
                        .as_str()
                        .unwrap(),
                )
                .unwrap()
                .try_into()
                .unwrap(),
            ),
            round_response.children()[0].signatures().to_vec(),
        )
        .unwrap();
        assert_eq!(account.network, NetworkId::Mainnet);
        assert_eq!(request.network, NetworkId::Mainnet);
        assert_eq!(request.account_commitment, account.account_commitment);
        assert_eq!(
            Message::AccountExport(account).encode().unwrap(),
            account_bytes
        );
        assert_eq!(
            Message::SigningRoundRequest(round.clone())
                .encode()
                .unwrap(),
            request_bytes
        );
        assert_eq!(round_response.encode().unwrap(), response_bytes);
        let manifest: serde_json::Value = serde_json::from_slice(include_bytes!(concat!(
            "../../../fixtures/native-vault-v2/mainnet/",
            "mainnet-manifest.json"
        )))
        .unwrap();
        let review_hash = ReviewHash::new(
            hex::decode(manifest["review_hash"].as_str().unwrap())
                .unwrap()
                .try_into()
                .unwrap(),
        );
        let finalized = crate::finalization::verify_and_finalize(
            include_bytes!(concat!(
                "../../../fixtures/native-vault-v2/mainnet/",
                "mainnet-proven.pczt"
            )),
            &request,
            review_hash,
            &response,
        )
        .unwrap();
        assert_eq!(finalized.txid, finalized.effect_hash);
    }

    #[test]
    fn checked_in_mainnet_transport_and_receive_catalog_reproduce() {
        let request = include_bytes!(concat!(
            "../../../fixtures/native-vault-v2/mainnet/",
            "mainnet-request.cbor"
        ));
        assert_eq!(
            request_frames(request).unwrap(),
            include_bytes!(concat!(
                "../../../fixtures/native-vault-v2/mainnet/",
                "mainnet-request-frames.json"
            ))
        );
        let receive: serde_json::Value = serde_json::from_slice(include_bytes!(concat!(
            "../../../fixtures/native-vault-v2/mainnet/",
            "mainnet-receive-addresses.json"
        )))
        .unwrap();
        assert_eq!(receive["network"], "mainnet");
        assert_eq!(receive["cases"].as_array().unwrap().len(), 6);
        assert!(receive["cases"].as_array().unwrap().iter().all(|case| {
            case["address"]
                .as_str()
                .is_some_and(|address| address.starts_with('u'))
        }));
    }
}
