//! A single post-quantum review in the signing round carrier.
use super::*;
use vault_protocol::{RequestDigest, RequestId, ReviewHash, pq_transparent::PqTransparentRequest};
use vault_store::native_vault::pq_transparent::{
    PqAction, PqOutputKind, PqOutputRole, PqReview, PqSpend,
};

#[derive(Serialize)]
struct PqContent<'a> {
    network: &'static str,
    account_commitment: HexBytes<'a>,
    expiry_height: u32,
    input_kind: &'static str,
    input_zat: u64,
    action: &'static str,
    headline_zat: u64,
    recipient_count: usize,
    fee_zat: u64,
    fee_above_standard: bool,
    change_index_unusual: bool,
    total_leaving_zat: u64,
    kept_zat: u64,
    outputs: Vec<PqOutputJson<'a>>,
}

#[derive(Serialize)]
struct PqOutputJson<'a> {
    kind: &'static str,
    address: &'a str,
    amount_zat: u64,
    role: &'static str,
    headline: bool,
}

/// Returns the projection and the total it reports as leaving the account.
pub(crate) fn encode_pq_transparent_review_json(
    request: &PqTransparentRequest,
    review: &PqReview,
    projected_response_canonical_bytes: usize,
    projected_response_fragment_count: usize,
) -> Result<(Zeroizing<Vec<u8>>, u64), VaultNativeStatus> {
    let action = review.action();
    let total_leaving_zat = review.total_leaving();
    let account = request.account_commitment();
    let json = encode_single_round(
        request.request_id(),
        request.network(),
        &account,
        request.request_digest(),
        review.hash(),
        RoundResponseGeometryJson {
            canonical_bytes: projected_response_canonical_bytes,
            fragment_count: projected_response_fragment_count,
            max_qr_side: None,
            qr_payload_bytes: None,
        },
        PqContent {
            network: testnet(request.network())?,
            account_commitment: HexBytes(account.as_bytes()),
            expiry_height: review.expiry_height(),
            input_kind: match review.spend() {
                PqSpend::PqCoins { .. } => "pq_transparent",
                PqSpend::MoveIn { .. } => "transparent",
            },
            input_zat: review.input_value(),
            action: match action {
                PqAction::Send => "send",
                PqAction::MoveIn => "move_in",
                PqAction::MoveOut => "move_out",
                PqAction::Shielding => "shielding",
            },
            headline_zat: review.headline_value(),
            recipient_count: review.recipient_count(),
            fee_zat: review.fee(),
            fee_above_standard: review.fee_above_standard(),
            change_index_unusual: review.change_index_unusual(),
            total_leaving_zat,
            kept_zat: review.kept_value(),
            outputs: review
                .outputs()
                .iter()
                .map(|output| PqOutputJson {
                    kind: match output.kind() {
                        PqOutputKind::Transparent => "transparent",
                        PqOutputKind::PqTransparent => "pq_transparent",
                        PqOutputKind::TransparentChange => "transparent_change",
                        PqOutputKind::Shielded => "shielded",
                    },
                    address: output.address(),
                    amount_zat: output.value(),
                    role: match output.role() {
                        PqOutputRole::Recipient => "recipient",
                        PqOutputRole::OwnAddressPayment => "own_address_payment",
                        PqOutputRole::VerifiedReturn => "verified_return",
                    },
                    headline: output.in_headline(action),
                })
                .collect(),
        },
    )?;
    Ok((json, total_leaving_zat))
}

fn testnet(network: NetworkId) -> Result<&'static str, VaultNativeStatus> {
    match network {
        NetworkId::Mainnet => Err(VaultNativeStatus::NetworkMismatch),
        NetworkId::Testnet => Ok("testnet"),
    }
}

/// Wraps one post-quantum request as the only round of its own operation.
fn encode_single_round(
    request_id: RequestId,
    network: NetworkId,
    account_commitment: &vault_protocol::AccountCommitment,
    digest: RequestDigest,
    review: ReviewHash,
    projected_response_geometry: RoundResponseGeometryJson,
    content: impl Serialize,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    serialize_round_review_json(
        &RoundReviewJson {
            schema_version: 3,
            profile: "signing_request",
            purpose: "pq_transparent",
            operation_id: HexBytes(request_id.as_bytes()),
            request_digest: HexBytes(digest.as_bytes()),
            network: testnet(network)?,
            account_commitment: HexBytes(account_commitment.as_bytes()),
            member_count: 1,
            review_binding: HexBytes(review.as_bytes()),
            projected_response_geometry,
            content,
        },
        MAX_OUTPUT_BYTES,
    )
}
