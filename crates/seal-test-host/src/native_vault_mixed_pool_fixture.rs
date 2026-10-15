//! Public entropy-zero vault vectors for the closed mixed-pool mobile profile.

use std::{fs, path::Path};

use anyhow::{Context, Result, ensure};
use seal_core::{
    AccountContext,
    mixed_pool::{
        MixedPoolPolicy, sign_mixed_pool_authorized, validate_mixed_pool_signing_request,
    },
};
use seal_protocol::{
    AccountCapabilities, AccountExport, Message, NetworkId, RequestId, SeedFingerprint,
    SigningRequest, UrFragmentEncoder,
};
use serde_json::json;

use crate::{
    finalization::verify_and_finalize,
    fixture::{SYNTHETIC_VAULT_SEED, sha256},
    mixed_pool_fixture::{build_mixed_pool_fixture_for_seed, prove_mixed_pool_fixture},
    read_captured_response,
};

const REQUEST_ID: [u8; 32] = [0x75; 32];
const FRAGMENT_DATA_BYTES: usize = 250;
const ARTIFACT_NAMES: [&str; 9] = [
    "account-export.cbor",
    "request.cbor",
    "response.cbor",
    "review.json",
    "request-frames.json",
    "base.pczt",
    "signer-view.pczt",
    "proven.pczt",
    "final.tx",
];

/// Exports core-derived public review data, not a captured native app reply.
pub fn write_public_native_vault_fixture(destination: &Path) -> Result<()> {
    ensure!(!destination.exists(), "destination already exists");
    let fixture = build_mixed_pool_fixture_for_seed(&SYNTHETIC_VAULT_SEED)?;
    let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(&SYNTHETIC_VAULT_SEED)
        .context("derive public vault fingerprint")?;
    // The first mixed profile uses the same account FVK. These existing bits
    // do not advertise that an application has passed mixed-pool acceptance.
    let capabilities = AccountCapabilities::new(
        AccountCapabilities::VERIFY_ORCHARD_RECEIVE | AccountCapabilities::SIGN_IRONWOOD,
    )?;
    let account = AccountExport::new(
        NetworkId::Testnet,
        0,
        SeedFingerprint::new(fingerprint.to_bytes()),
        fixture.account_ufvk.clone(),
        capabilities,
    )?;
    let request = SigningRequest::new(
        RequestId::new(REQUEST_ID),
        NetworkId::Testnet,
        account.account_commitment,
        fixture.signer_pczt.clone(),
    )?;
    let context = AccountContext::from_ufvk(
        account.network,
        &account.canonical_ufvk,
        account.account_commitment,
    )?;
    let validated = validate_mixed_pool_signing_request(
        MixedPoolPolicy::bounded_testnet(),
        &request,
        &context,
    )?;
    ensure!(
        validated.effect_hash() == &fixture.effect_hash,
        "review and original PCZT effects differ"
    );
    let review = validated.review().clone();
    let review_hash = *validated.review_hash();
    let response =
        sign_mixed_pool_authorized(validated.authorize_for_test(), &SYNTHETIC_VAULT_SEED)?;
    let proven = prove_mixed_pool_fixture(&fixture)?;
    let finalized = verify_and_finalize(&proven, &request, review_hash, &response)?;
    ensure!(
        finalized.txid == fixture.effect_hash && finalized.effect_hash == fixture.effect_hash,
        "final transaction effects differ"
    );

    let request_message = Message::SigningRequest(request.clone());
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
    let artifacts = [
        (
            "account-export.cbor",
            Message::AccountExport(account.clone()).encode()?,
        ),
        ("request.cbor", request_message.encode()?),
        (
            "response.cbor",
            Message::SigningResponse(response).encode()?,
        ),
        ("review.json", serde_json::to_vec_pretty(&review)?),
        ("request-frames.json", frame_wire),
        ("base.pczt", fixture.base_pczt),
        ("signer-view.pczt", fixture.signer_pczt),
        ("proven.pczt", proven),
        ("final.tx", finalized.bytes),
    ];
    fs::create_dir(destination)?;
    let mut hashes = serde_json::Map::new();
    for (name, bytes) in artifacts {
        fs::write(destination.join(name), &bytes)?;
        hashes.insert(
            name.to_owned(),
            json!({"bytes": bytes.len(), "sha256": hex::encode(sha256(&bytes))}),
        );
    }
    fs::write(
        destination.join("manifest.json"),
        serde_json::to_vec_pretty(&json!({
            "schema": "seal-mobile-mixed-pool-native-vault-fixture-v1",
            "synthetic_only": true,
            "synthetic_seed_public": true,
            "source": "public BIP39 entropy-zero native vault account",
            "review_provenance": "core validator output; not a captured native app envelope",
            "profile": "mixed_pool_v1",
            "request_id": hex::encode(REQUEST_ID),
            "bindings": {
                "account_commitment": hex::encode(account.account_commitment.as_bytes()),
                "request_digest": hex::encode(request.request_digest.as_bytes()),
                "review_hash": hex::encode(review_hash.as_bytes()),
                "effect_hash": hex::encode(fixture.effect_hash),
                "final_txid": hex::encode(finalized.txid),
            },
            "verification": {
                "signer": "verifies both owned pools and revalidates the immutable PCZT before signing",
                "host": "applies both signatures to the original proven PCZT and extracts final.tx",
            },
            "physical_acceptance": "pending",
            "artifacts": hashes,
        }))?,
    )?;
    Ok(())
}

/// Checks a bounded captured response against the exact original fixture PCZT.
pub fn verify_captured_response(fixture_directory: &Path, response_path: &Path) -> Result<()> {
    let Message::AccountExport(account) =
        Message::decode(&fs::read(fixture_directory.join("account-export.cbor"))?)?
    else {
        anyhow::bail!("invalid fixture account")
    };
    let Message::SigningRequest(request) =
        Message::decode(&fs::read(fixture_directory.join("request.cbor"))?)?
    else {
        anyhow::bail!("invalid fixture request")
    };
    let Message::SigningResponse(response) =
        Message::decode(&read_captured_response(response_path)?)?
    else {
        anyhow::bail!("captured message is not a signing response")
    };
    let context = AccountContext::from_ufvk(
        account.network,
        &account.canonical_ufvk,
        account.account_commitment,
    )?;
    let validated = validate_mixed_pool_signing_request(
        MixedPoolPolicy::bounded_testnet(),
        &request,
        &context,
    )?;
    let manifest: serde_json::Value =
        serde_json::from_slice(&fs::read(fixture_directory.join("manifest.json"))?)?;
    ensure!(
        manifest["schema"] == "seal-mobile-mixed-pool-native-vault-fixture-v1"
            && manifest["profile"] == "mixed_pool_v1"
            && manifest["synthetic_only"] == true
            && manifest["synthetic_seed_public"] == true
            && manifest["source"] == "public BIP39 entropy-zero native vault account"
            && manifest["review_provenance"]
                == "core validator output; not a captured native app envelope"
            && manifest["physical_acceptance"] == "pending"
            && request.request_id.as_bytes() == &REQUEST_ID
            && manifest["request_id"] == hex::encode(REQUEST_ID),
        "fixture provenance differs from its closed public profile"
    );
    ensure!(
        manifest["bindings"]
            == json!({
                "account_commitment": hex::encode(account.account_commitment.as_bytes()),
                "request_digest": hex::encode(request.request_digest.as_bytes()),
                "review_hash": hex::encode(validated.review_hash().as_bytes()),
                "effect_hash": hex::encode(validated.effect_hash()),
                "final_txid": hex::encode(validated.effect_hash()),
            }),
        "fixture bindings differ from the independently validated request"
    );
    let artifacts = manifest["artifacts"]
        .as_object()
        .context("fixture artifacts")?;
    ensure!(
        artifacts.len() == ARTIFACT_NAMES.len(),
        "fixture artifact set differs"
    );
    for name in ARTIFACT_NAMES {
        let bytes = fs::read(fixture_directory.join(name))?;
        ensure!(
            artifacts.get(name)
                == Some(&json!({
                    "bytes": bytes.len(), "sha256": hex::encode(sha256(&bytes)),
                })),
            "fixture artifact bytes differ: {name}"
        );
    }
    let review: serde_json::Value =
        serde_json::from_slice(&fs::read(fixture_directory.join("review.json"))?)?;
    ensure!(
        review == serde_json::to_value(validated.review())?,
        "fixture review differs"
    );
    ensure!(
        fs::read(fixture_directory.join("signer-view.pczt"))? == request.pczt(),
        "fixture signer view differs from its request"
    );
    let finalized = verify_and_finalize(
        &fs::read(fixture_directory.join("proven.pczt"))?,
        &request,
        *validated.review_hash(),
        &response,
    )?;
    ensure!(
        finalized.txid == *validated.effect_hash(),
        "captured response effects differ from its original PCZT"
    );
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn public_fixture_round_trip_preserves_both_pools_and_refuses_partial_response() {
        let directory = tempfile::tempdir().unwrap();
        let destination = directory.path().join("mixed");
        write_public_native_vault_fixture(&destination).unwrap();
        assert!(write_public_native_vault_fixture(&destination).is_err());
        let response_path = destination.join("response.cbor");
        verify_captured_response(&destination, &response_path).unwrap();
        let Message::SigningResponse(mut response) =
            Message::decode(&fs::read(&response_path).unwrap()).unwrap()
        else {
            panic!("fixture response");
        };
        response.signatures.pop();
        let partial = directory.path().join("partial.cbor");
        fs::write(
            &partial,
            Message::SigningResponse(response).encode().unwrap(),
        )
        .unwrap();
        assert!(verify_captured_response(&destination, &partial).is_err());
        let review: serde_json::Value =
            serde_json::from_slice(&fs::read(destination.join("review.json")).unwrap()).unwrap();
        assert_eq!(review["inputs"].as_array().unwrap().len(), 2);
        assert_eq!(review["orchard_value_balance_zat"], 600_000);
        assert_eq!(review["ironwood_value_balance_zat"], -580_000);
        let manifest_path = destination.join("manifest.json");
        let original = fs::read(&manifest_path).unwrap();
        for field in [
            "schema",
            "synthetic_only",
            "synthetic_seed_public",
            "request_id",
            "source",
            "review_provenance",
            "physical_acceptance",
        ] {
            let mut manifest: serde_json::Value = serde_json::from_slice(&original).unwrap();
            manifest[field] = json!("substituted");
            fs::write(&manifest_path, serde_json::to_vec(&manifest).unwrap()).unwrap();
            assert!(
                verify_captured_response(&destination, &response_path).is_err(),
                "{field}"
            );
        }
        for field in [
            "account_commitment",
            "request_digest",
            "review_hash",
            "effect_hash",
            "final_txid",
        ] {
            let mut manifest: serde_json::Value = serde_json::from_slice(&original).unwrap();
            manifest["bindings"][field] = json!(hex::encode([0xff; 32]));
            fs::write(&manifest_path, serde_json::to_vec(&manifest).unwrap()).unwrap();
            assert!(
                verify_captured_response(&destination, &response_path).is_err(),
                "{field}"
            );
        }
        let mut manifest: serde_json::Value = serde_json::from_slice(&original).unwrap();
        manifest["artifacts"]["review.json"]["sha256"] = json!("substituted");
        fs::write(&manifest_path, serde_json::to_vec(&manifest).unwrap()).unwrap();
        assert!(verify_captured_response(&destination, &response_path).is_err());
        fs::write(&manifest_path, &original).unwrap();
        fs::write(destination.join("review.json"), b"{}").unwrap();
        assert!(verify_captured_response(&destination, &response_path).is_err());
    }
}
