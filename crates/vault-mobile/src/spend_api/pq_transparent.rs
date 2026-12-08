//! Review projection of one post-quantum payment.
//!
//! Native code validates it as a payment round of one member, without reading
//! that member. Flutter recognizes the member by its `kind`.
use super::*;
use vault_protocol::pq_transparent::PqTransparentRequest;
use vault_store::native_vault::pq_transparent::{PqOutputKind, PqReview};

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
        .filter(|output| !output.is_claimed_change())
        .try_fold(0u64, |sum, output| sum.checked_add(output.value()))
        .ok_or(VaultNativeStatus::ResourceLimit)?;
    let total_leaving_zat = external_zat
        .checked_add(review.fee())
        .ok_or(VaultNativeStatus::ResourceLimit)?;
    let claimed_zat = review
        .input_value()
        .checked_sub(total_leaving_zat)
        .ok_or(VaultNativeStatus::InvalidInput)?;
    let request_id = request.request_id();
    let digest = request.request_digest();
    let account = request.account_commitment();
    let hash = review.hash();
    let wrapper = RoundReviewJson {
        schema_version: 2,
        profile: "signing_round_v1",
        purpose: "payment",
        operation_id: HexBytes(request_id.as_bytes()),
        manifest_digest: HexBytes(digest.as_bytes()),
        round_index: 0,
        round_count: 1,
        first_ordinal: 0,
        end_ordinal: 1,
        expected_prefix_digest: None,
        projected_prefix_digest: HexBytes(digest.as_bytes()),
        final_round: true,
        review_binding: HexBytes(hash.as_bytes()),
        projected_response_geometry: RoundResponseGeometryJson {
            canonical_bytes: projected_response_canonical_bytes,
            fragment_count: projected_response_fragment_count,
            max_qr_side: None,
            qr_payload_bytes: None,
        },
        content: PqContent {
            fee_zat: review.fee(),
            fee_above_standard: review.fee_above_standard(),
            change_index_unusual: false,
            total_leaving_zat,
            pools: [RoundAggregatePoolJson {
                pool: "transparent",
                input_zat: review.input_value(),
                owned_output_zat: claimed_zat,
                external_output_zat: external_zat,
                net_zat: DecimalI128(i128::from(total_leaving_zat)),
            }],
            verified_intermediates: RoundIntermediates(&[]),
            members: [PqMemberEnvelope {
                global_ordinal: 0,
                change_index_unusual: false,
                review: PqMemberJson {
                    schema_version: 3,
                    kind: "pq_transparent",
                    network: match request.network() {
                        NetworkId::Mainnet => return Err(VaultNativeStatus::NetworkMismatch),
                        NetworkId::Testnet => "testnet",
                    },
                    account_commitment: HexBytes(account.as_bytes()),
                    expiry_height: review.expiry_height(),
                    input_zat: review.input_value(),
                    fee_zat: review.fee(),
                    fee_above_standard: review.fee_above_standard(),
                    change_index_unusual: false,
                    inputs: RoundInputs(&[]),
                    opaque_zero_outputs: RoundOpaqueZeroOutputCounts(&[]),
                    outputs: review
                        .outputs()
                        .iter()
                        .map(|output| PqOutputJson {
                            kind: match output.kind() {
                                PqOutputKind::Transparent => "transparent",
                                PqOutputKind::PqTransparent => "pq_transparent",
                            },
                            address: output.address(),
                            amount_zat: output.value(),
                            claimed_change: output.is_claimed_change(),
                        })
                        .collect(),
                },
            }],
        },
    };
    Ok((
        serialize_round_review_json(&wrapper, MAX_OUTPUT_BYTES)?,
        total_leaving_zat,
    ))
}
