//! Exact current-round verification for public synthetic account fixtures.
use crate::finalization::{FinalizedTransaction, verify_and_finalize};
use anyhow::{Context, Result, ensure};
use std::{fs, path::Path};
use vault_core::{
    signing_account::SigningAccountContext, signing_round_verification::prepare_request,
    spend::SpendPolicy,
};
use vault_protocol::signing_round::{SigningRoundRequest, SigningRoundResponse};
use vault_protocol::{Message, NetworkId, SigningResponse};

pub fn verify_response(bytes: &[u8]) -> Result<FinalizedTransaction> {
    verify_response_for_network(bytes, NetworkId::Testnet)
}

pub fn verify_response_for_network(
    bytes: &[u8],
    network: NetworkId,
) -> Result<FinalizedTransaction> {
    let (account_bytes, request_bytes, proven): (&[u8], &[u8], &[u8]) = match network {
        NetworkId::Testnet => (
            include_bytes!("../../../fixtures/hash-domains-v1/native-vault/account-export.cbor"),
            include_bytes!("../../../fixtures/hash-domains-v1/native-vault/request.cbor"),
            include_bytes!("../../../fixtures/native-vault/proven.pczt"),
        ),
        NetworkId::Mainnet => (
            include_bytes!(
                "../../../fixtures/hash-domains-v1/native-vault-v2/mainnet/mainnet-account-export.cbor"
            ),
            include_bytes!(
                "../../../fixtures/hash-domains-v1/native-vault-v2/mainnet/mainnet-request.cbor"
            ),
            include_bytes!("../../../fixtures/native-vault-v2/mainnet/mainnet-proven.pczt"),
        ),
    };
    let Message::AccountExport(account) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::Account.as_str(),
        account_bytes,
    )?
    else {
        anyhow::bail!("account fixture")
    };
    ensure!(account.network == network, "fixture network");
    let context = SigningAccountContext::from_account_export(&account)?;
    let round = SigningRoundRequest::decode(request_bytes)?;
    ensure!(round.children().len() == 1, "single member fixture");
    let prepared = prepare_request(
        &context,
        SpendPolicy::provisional(network),
        round.clone(),
        crate::round_fixture::limits(),
    )
    .map_err(|e| anyhow::anyhow!("{e:?}"))?;
    let review_hash = prepared
        .member_review_hashes()
        .next()
        .context("member hash")?
        .1;
    let response = SigningRoundResponse::decode(bytes)?;
    ensure!(response.encode()? == bytes, "canonical round response");
    prepared
        .verify_response(bytes)
        .map_err(|e| anyhow::anyhow!("{e:?}"))?;
    let child = round.children()[0].request();
    let member = SigningResponse::new(
        child.request_id,
        child.account_commitment,
        child.request_digest,
        review_hash,
        response.children()[0].signatures().to_vec(),
    )?;
    let finalized = verify_and_finalize(proven, child, review_hash, &member)?;
    ensure!(
        finalized.txid == finalized.effect_hash && !finalized.bytes.is_empty(),
        "final effects differ"
    );
    Ok(finalized)
}

pub fn write_fixture(destination: &Path) -> Result<()> {
    crate::qr_fixture::write_vault_request_fixture(destination)?;
    fs::copy(
        destination.join("frames.json"),
        destination.join("request-frames.json"),
    )?;
    fs::write(
        destination.join("request.cbor"),
        include_bytes!("../../../fixtures/hash-domains-v1/native-vault/request.cbor"),
    )?;
    fs::write(
        destination.join("review.json"),
        include_bytes!("../../../fixtures/hash-domains-v1/native-vault/review.json"),
    )?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn round_response_is_bound_to_the_exact_native_fixture() {
        let original =
            include_bytes!("../../../fixtures/hash-domains-v1/native-vault/response.cbor");
        assert!(verify_response(original).is_ok());
        let mut changed = original.to_vec();
        *changed.last_mut().unwrap() ^= 1;
        assert!(verify_response(&changed).is_err());
    }
}
