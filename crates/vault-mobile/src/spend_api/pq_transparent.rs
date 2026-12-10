//! Review projections of one post-quantum payment and of one request for public
//! keys.
//!
//! Native code validates a payment as a payment round of one member, without
//! reading that member. Flutter recognizes the member by its `kind`. A request
//! for keys has its own purpose, so nothing takes it for a payment.
use super::*;
use vault_protocol::{
    RequestDigest, RequestId, ReviewHash, pq_keys::PqKeysRequest,
    pq_transparent::PqTransparentRequest,
};
use vault_store::native_vault::pq_transparent::{PqOutputKind, PqReview, PqSpend};

#[derive(Serialize)]
struct PqContent<'a> {
    fee_zat: u64,
    fee_above_standard: bool,
    change_index_unusual: bool,
    total_leaving_zat: u64,
    pools: [RoundAggregatePoolJson; 1],
    verified_intermediates: RoundIntermediates<'a>,
    members: [PqMemberEnvelope<'a>; 1],
}

#[derive(Serialize)]
struct PqMemberEnvelope<'a> {
    global_ordinal: u32,
    change_index_unusual: bool,
    review: PqMemberJson<'a>,
}

#[derive(Serialize)]
struct PqMemberJson<'a> {
    schema_version: u8,
    kind: &'static str,
    network: &'static str,
    account_commitment: HexBytes<'a>,
    expiry_height: u32,
    input_zat: u64,
    fee_zat: u64,
    fee_above_standard: bool,
    change_index_unusual: bool,
    inputs: RoundInputs<'a>,
    opaque_zero_outputs: RoundOpaqueZeroOutputCounts<'a>,
    outputs: Vec<PqOutputJson<'a>>,
}

#[derive(Serialize)]
struct PqOutputJson<'a> {
    kind: &'static str,
    address: &'a str,
    amount_zat: u64,
    /// The host's claim, which signing enforces and this review does not prove.
    /// An own transparent or shielded output is proven, so it carries none.
    claimed_change: bool,
}

/// Returns the projection and the total it reports as leaving the account.
pub(crate) fn encode_pq_transparent_review_json(
    request: &PqTransparentRequest,
    review: &PqReview,
    projected_response_canonical_bytes: usize,
    projected_response_fragment_count: usize,
) -> Result<(Zeroizing<Vec<u8>>, u64), VaultNativeStatus> {
    let external_zat = review
        .outputs()
        .iter()
        .filter(|output| !output.stays_in_account())
        .try_fold(0u64, |sum, output| sum.checked_add(output.value()))
        .ok_or(VaultNativeStatus::ResourceLimit)?;
    let total_leaving_zat = external_zat
        .checked_add(review.fee())
        .ok_or(VaultNativeStatus::ResourceLimit)?;
    let kept_zat = review
        .input_value()
        .checked_sub(total_leaving_zat)
        .ok_or(VaultNativeStatus::InvalidInput)?;
    let account = request.account_commitment();
    let json = encode_single_round(
        "payment",
        request.request_id(),
        request.request_digest(),
        review.hash(),
        RoundResponseGeometryJson {
            canonical_bytes: projected_response_canonical_bytes,
            fragment_count: projected_response_fragment_count,
            max_qr_side: None,
            qr_payload_bytes: None,
        },
        PqContent {
            fee_zat: review.fee(),
            fee_above_standard: review.fee_above_standard(),
            change_index_unusual: review.change_index_unusual(),
            total_leaving_zat,
            pools: [RoundAggregatePoolJson {
                pool: "transparent",
                input_zat: review.input_value(),
                owned_output_zat: kept_zat,
                external_output_zat: external_zat,
                net_zat: DecimalI128(i128::from(total_leaving_zat)),
            }],
            verified_intermediates: RoundIntermediates(&[]),
            members: [PqMemberEnvelope {
                global_ordinal: 0,
                change_index_unusual: review.change_index_unusual(),
                review: PqMemberJson {
                    schema_version: 3,
                    kind: match review.spend() {
                        PqSpend::PqCoins { .. } => "pq_transparent",
                        PqSpend::MoveIn { .. } => "pq_move_in",
                    },
                    network: testnet(request.network())?,
                    account_commitment: HexBytes(account.as_bytes()),
                    expiry_height: review.expiry_height(),
                    input_zat: review.input_value(),
                    fee_zat: review.fee(),
                    fee_above_standard: review.fee_above_standard(),
                    change_index_unusual: review.change_index_unusual(),
                    inputs: RoundInputs(&[]),
                    opaque_zero_outputs: RoundOpaqueZeroOutputCounts(&[]),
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
                            claimed_change: output.is_claimed_change(),
                        })
                        .collect(),
                },
            }],
        },
    )?;
    Ok((json, total_leaving_zat))
}

#[derive(Serialize)]
struct PqKeysContent<'a> {
    members: [PqKeysMemberEnvelope<'a>; 1],
}

#[derive(Serialize)]
struct PqKeysMemberEnvelope<'a> {
    global_ordinal: u32,
    review: PqKeysMemberJson<'a>,
}

#[derive(Serialize)]
struct PqKeysMemberJson<'a> {
    network: &'static str,
    account_commitment: HexBytes<'a>,
    key_count: u8,
}

pub(crate) fn encode_pq_keys_review_json(
    request: &PqKeysRequest,
    review: ReviewHash,
    projected_response_canonical_bytes: usize,
    projected_response_fragment_count: usize,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    let account = request.account_commitment();
    encode_single_round(
        "pq_keys",
        request.request_id(),
        request.request_digest(),
        review,
        RoundResponseGeometryJson {
            canonical_bytes: projected_response_canonical_bytes,
            fragment_count: projected_response_fragment_count,
            max_qr_side: None,
            qr_payload_bytes: None,
        },
        PqKeysContent {
            members: [PqKeysMemberEnvelope {
                global_ordinal: 0,
                review: PqKeysMemberJson {
                    network: testnet(request.network())?,
                    account_commitment: HexBytes(account.as_bytes()),
                    key_count: request.count(),
                },
            }],
        },
    )
}

fn testnet(network: NetworkId) -> Result<&'static str, VaultNativeStatus> {
    match network {
        NetworkId::Mainnet => Err(VaultNativeStatus::NetworkMismatch),
        NetworkId::Testnet => Ok("testnet"),
    }
}

/// Wraps one post-quantum request as the only round of its own operation.
fn encode_single_round(
    purpose: &'static str,
    request_id: RequestId,
    digest: RequestDigest,
    review: ReviewHash,
    projected_response_geometry: RoundResponseGeometryJson,
    content: impl Serialize,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    serialize_round_review_json(
        &RoundReviewJson {
            schema_version: 2,
            profile: "signing_round_v1",
            purpose,
            operation_id: HexBytes(request_id.as_bytes()),
            manifest_digest: HexBytes(digest.as_bytes()),
            round_index: 0,
            round_count: 1,
            first_ordinal: 0,
            end_ordinal: 1,
            expected_prefix_digest: None,
            projected_prefix_digest: HexBytes(digest.as_bytes()),
            final_round: true,
            review_binding: HexBytes(review.as_bytes()),
            projected_response_geometry,
            content,
        },
        MAX_OUTPUT_BYTES,
    )
}
