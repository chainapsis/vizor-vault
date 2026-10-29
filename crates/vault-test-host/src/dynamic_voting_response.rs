//! Custody-free verification of a captured voting round and producer originals.

use anyhow::{Context, Result, ensure};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use vault_core::{
    signing_account::SigningAccountContext,
    signing_round_verification::{self as rounds, SigningPurpose, SigningRoundLimits},
    spend_v2::SpendPolicyV2,
};
use vault_protocol::{Message, PoolId, signing_round::SigningRoundRequest};

/// Verifies captured bytes without fixture lookup, secret retrieval or signing.
/// Source provenance and native database completion remain separate caller gates.
pub fn verify_dynamic_voting_response(
    account_export_bytes: &[u8],
    request_bytes: &[u8],
    response_bytes: &[u8],
    original_pczts: &[&[u8]],
) -> Result<Value> {
    ensure!(
        account_export_bytes.len() <= 2048,
        "account export exceeds capture bound"
    );
    ensure!(
        request_bytes.len() <= 64 * 1024,
        "request exceeds capture bound"
    );
    ensure!(
        response_bytes.len() <= 64 * 1024,
        "response exceeds capture bound"
    );
    ensure!(
        (1..=2).contains(&original_pczts.len()),
        "expected one or two producer originals"
    );
    ensure!(
        original_pczts
            .iter()
            .all(|pczt| !pczt.is_empty() && pczt.len() <= vault_protocol::MAX_PCZT_BYTES),
        "original PCZT exceeds capture bound"
    );
    let Message::AccountExport(pairing) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::Account.as_str(),
        account_export_bytes,
    )?
    else {
        anyhow::bail!("captured account is not an account export")
    };
    let context = SigningAccountContext::from_account_export(&pairing).map_err(debug_error)?;
    let request = SigningRoundRequest::decode(request_bytes)?;
    ensure!(
        request.round_index() == 0
            && request.expected_prefix_digest().is_none()
            && request.manifest().is_some(),
        "capture is not a round-zero request"
    );
    let network = match request.network() {
        vault_protocol::NetworkId::Mainnet => "mainnet",
        vault_protocol::NetworkId::Testnet => "testnet",
    };
    ensure!(
        request.children().len() == original_pczts.len(),
        "producer original count differs from request"
    );
    let limits =
        SigningRoundLimits::new(2, 4096, 2, 256 * 1024, 256 * 1024, 2).map_err(debug_error)?;
    let prepared = rounds::prepare_round_zero(
        &context,
        SpendPolicyV2::provisional(request.network()),
        request,
        limits,
    )
    .map_err(debug_error)?;
    ensure!(
        prepared.final_round() && prepared.review().purpose() == SigningPurpose::VotingDelegation,
        "capture is not one complete voting round"
    );
    ensure!(
        prepared.review().fee_zat() == 0 && prepared.review().total_leaving_zat() == 0,
        "voting capture unexpectedly moves funds"
    );
    let voting = prepared
        .review()
        .voting_delegation()
        .context("missing voting review")?;
    let member_amounts = prepared
        .member_reviews()
        .map(|(_, member)| {
            member
                .voting_delegation()
                .context("non-voting member")
                .map(|review| review.delegated_amount_zat)
        })
        .collect::<Result<Vec<_>>>()?;
    let member_digests = prepared
        .member_reviews()
        .map(|(_, member)| {
            member
                .voting_delegation()
                .context("non-voting member")
                .map(|review| hex::encode(review.request_digest))
        })
        .collect::<Result<Vec<_>>>()?;
    let mut receipt = json!({
        "schema": "seal.dynamic-voting-response-verification.v1",
        "network": network, "accountCommitment": hex::encode(context.account_export().account_commitment.as_bytes()),
        "accountExportSha256": sha256(account_export_bytes), "requestSha256": sha256(request_bytes),
        "responseSha256": sha256(response_bytes), "originalPcztSha256": original_pczts.iter().map(|pczt| sha256(pczt)).collect::<Vec<_>>(),
        "roundId": hex::encode(voting.round_id), "roundName": voting.round_name,
        "snapshotHeight": voting.snapshot_height, "hotkeyAddress": voting.hotkey_address,
        "rawAmountZat": voting.raw_amount_zat, "delegatedAmountZat": voting.delegated_amount_zat,
        "memberDelegatedAmountsZat": member_amounts, "feeZat": 0, "totalLeavingZat": 0,
        "memberRequestDigests": member_digests,
    });
    let verified = prepared
        .verify_response(response_bytes)
        .map_err(debug_error)?;
    let children = verified.response().children();
    ensure!(
        children.len() == original_pczts.len(),
        "response omitted a producer original"
    );
    let mut signature_mapping = Vec::with_capacity(children.len());
    for (ordinal, (child, original)) in children.iter().zip(original_pczts).enumerate() {
        ensure!(
            child.global_ordinal() == ordinal as u32 && child.response().signatures.len() == 1,
            "voting response changed positional signature mapping"
        );
        let signature = &child.response().signatures[0];
        ensure!(
            signature.pool == PoolId::Ironwood && signature.action_index == 0,
            "voting signature location changed"
        );
        let mut signer =
            pczt::roles::signer::Signer::new(pczt::Pczt::parse(original).map_err(debug_error)?)
                .map_err(debug_error)?;
        signer
            .apply_orchard_spend_auth_signature(
                &pczt::roles::signer::SpendAuthSignature::from_parts(
                    orchard::ValuePool::Ironwood,
                    0,
                    signature.signature,
                ),
            )
            .map_err(debug_error)?;
        signature_mapping.push(json!({
            "ordinal": ordinal, "pool": "ironwood", "actionIndex": 0,
            "originalPcztSha256": sha256(original),
        }));
    }
    receipt["memberCount"] = json!(children.len());
    receipt["signatureCount"] = json!(children.len());
    receipt["signatureMapping"] = json!(signature_mapping);
    Ok(receipt)
}

fn sha256(bytes: &[u8]) -> String {
    format!("{:x}", Sha256::digest(bytes))
}
fn debug_error(error: impl std::fmt::Debug) -> anyhow::Error {
    anyhow::anyhow!("{error:?}")
}
