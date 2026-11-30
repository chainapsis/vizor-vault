//! Independent schema-2 checks for the frozen public BIP39 vault fixture.

use std::{fs, path::Path};

use anyhow::{Context, Result, ensure};
use vault_core::{
    native_vault::VaultDraft,
    spend_v2::{
        SpendPolicyV2, ValidatedSpendV2, preflight_spend_v2,
        review_hash_for_account_projection_for_test,
    },
};
use vault_protocol::{Message, NetworkId, SigningRequest};

use crate::{
    finalization::{FinalizedTransaction, verify_and_finalize},
    native_producer_corpus::{
        historical_orchard_transparent_account, validate_historical_captured_account_identity,
    },
};

const REQUEST: &[u8] = include_bytes!("../../../fixtures/native-vault/request.cbor");
const PROVEN: &[u8] = include_bytes!("../../../fixtures/native-vault/proven.pczt");
const REVIEW: &[u8] = include_bytes!("../test-fixtures/native-spend-v2-review.json");

fn validated_request() -> Result<(SigningRequest, SigningRequest, ValidatedSpendV2)> {
    // Published entropy-zero BIP39 vector. This fixture controls no funds.
    let mut words = [0_u16; 24];
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(&words, NetworkId::Testnet)
        .map_err(|_| anyhow::anyhow!("restore public fixture failed"))?;
    let answers: Vec<_> = draft
        .confirmation_positions()
        .iter()
        .map(|position| words[*position as usize])
        .collect();
    let material = draft
        .confirm(&answers)
        .map_err(|_| anyhow::anyhow!("derive public fixture material failed"))?;
    let current_export = material
        .account_export()
        .map_err(|_| anyhow::anyhow!("derive public fixture account failed"))?;
    let account = material
        .into_review_context()
        .map_err(|_| anyhow::anyhow!("derive public fixture review context failed"))?;
    let historical_account = historical_orchard_transparent_account(NetworkId::Testnet)?;
    validate_historical_captured_account_identity(
        "shared spend fixture",
        &historical_account,
        &historical_account,
        &current_export,
    )?;
    let Message::SigningRequest(historical_request) =
        Message::decode_for_ur_type(vault_protocol::UrMessageType::SignRequest.as_str(), REQUEST)?
    else {
        anyhow::bail!("invalid frozen vault request");
    };
    ensure!(
        Message::SigningRequest(historical_request.clone()).encode()? == REQUEST
            && historical_request.account_commitment == historical_account.account_commitment
    );
    let current_request = SigningRequest::new(
        historical_request.request_id,
        historical_request.network,
        current_export.account_commitment,
        historical_request.pczt().to_vec(),
    )?;
    let validated = preflight_spend_v2(
        SpendPolicyV2::provisional(NetworkId::Testnet),
        current_request.clone(),
    )?
    .validate(&account)?;
    Ok((historical_request, current_request, validated))
}

pub fn verify_response(bytes: &[u8]) -> Result<FinalizedTransaction> {
    let message =
        Message::decode_for_ur_type(vault_protocol::UrMessageType::SignResponse.as_str(), bytes)?;
    ensure!(
        message.encode()? == bytes,
        "shared response must be canonical"
    );
    let Message::SigningResponse(response) = message else {
        anyhow::bail!("expected the public vault's sign-response family");
    };
    let (_, request, validated) = validated_request()?;
    let finalized = verify_and_finalize(PROVEN, &request, *validated.review_hash(), &response)
        .context("verify shared review, original signatures, proofs and effects")?;
    ensure!(
        finalized.effect_hash == *validated.effect_hash()
            && finalized.txid == finalized.effect_hash
            && !finalized.bytes.is_empty(),
        "shared transaction effects differ"
    );
    Ok(finalized)
}

pub fn write_fixture(destination: &Path) -> Result<()> {
    let (historical_request, _, validated) = validated_request()?;
    let historical_review_hash = review_hash_for_account_projection_for_test(
        validated.review(),
        historical_request.account_commitment,
        historical_request.request_digest,
    )?;
    let expected: serde_json::Value = serde_json::from_slice(REVIEW)?;
    ensure!(
        expected["schema_version"] == 2
            && expected["request_id"] == hex::encode(historical_request.request_id.as_bytes())
            && expected["request_digest"]
                == hex::encode(historical_request.request_digest.as_bytes())
            && expected["review_hash"] == hex::encode(historical_review_hash.as_bytes())
            && expected["account_commitment"]
                == hex::encode(historical_request.account_commitment.as_bytes())
            && expected["effect_hash"] == hex::encode(validated.effect_hash())
            && expected["shielded_sighash"] == hex::encode(validated.shielded_sighash()),
        "frozen synthetic shared review binding differs: id {}, request {}, review {}, account {}, effect {}, sighash {}",
        hex::encode(historical_request.request_id.as_bytes()),
        hex::encode(historical_request.request_digest.as_bytes()),
        hex::encode(historical_review_hash.as_bytes()),
        hex::encode(historical_request.account_commitment.as_bytes()),
        hex::encode(validated.effect_hash()),
        hex::encode(validated.shielded_sighash())
    );
    crate::qr_fixture::write_vault_request_fixture(destination)?;
    fs::copy(
        destination.join("frames.json"),
        destination.join("request-frames.json"),
    )?;
    fs::write(destination.join("request.cbor"), REQUEST)?;
    fs::write(destination.join("review.json"), REVIEW)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use vault_core::spend_v2::sign_spend_v2;

    #[test]
    fn shared_response_uses_new_review_and_original_proven_transaction() {
        let (_, _, validated) = validated_request().unwrap();
        let response = sign_spend_v2(
            validated.authorize_for_test(),
            &crate::fixture::SYNTHETIC_VAULT_SEED,
        )
        .unwrap();
        let wire = Message::SigningResponse(response.clone()).encode().unwrap();
        assert!(verify_response(&wire).is_ok());
        let legacy = include_bytes!("../../../fixtures/native-vault/response.cbor");
        assert!(verify_response(legacy).is_err());
        for mutation in 0..4 {
            let mut changed = response.clone();
            match mutation {
                0 => changed.review_hash = vault_protocol::ReviewHash::new([0; 32]),
                1 => changed.request_digest = vault_protocol::RequestDigest::new([0; 32]),
                2 => changed.signatures.clear(),
                _ => changed.signatures[0].signature[0] ^= 1,
            }
            let wire = Message::SigningResponse(changed).encode();
            assert!(wire.is_err() || verify_response(&wire.unwrap()).is_err());
        }
    }

    #[test]
    fn shared_fixture_keeps_the_original_request_and_native_review() {
        let directory = tempfile::tempdir().unwrap();
        write_fixture(directory.path()).unwrap();
        assert_eq!(
            fs::read(directory.path().join("request.cbor")).unwrap(),
            REQUEST
        );
        assert_eq!(
            fs::read(directory.path().join("review.json")).unwrap(),
            REVIEW
        );
        crate::qr_fixture::verify_vault_request_frames(
            &directory.path().join("request-frames.json"),
        )
        .unwrap();
    }
}
