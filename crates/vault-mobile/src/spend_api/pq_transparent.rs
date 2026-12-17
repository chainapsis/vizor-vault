//! A single post-quantum review in the signing round carrier.
use super::*;
use vault_core::bonsai::{PqAction, PqOutputKind, PqOutputRole, PqReview, PqSpend};
use vault_protocol::{RequestDigest, RequestId, ReviewHash, pq_transparent::PqTransparentRequest};
use zeroize::Zeroize;

pub(super) fn action_label(value: PqAction) -> &'static str {
    match value {
        PqAction::TexPayment => "tex_payment",
        PqAction::Send => "send",
        PqAction::MoveIn => "move_in",
        PqAction::MoveOut => "move_out",
        PqAction::Shielding => "shielding",
    }
}

pub(super) fn kind_label(value: PqOutputKind) -> &'static str {
    match value {
        PqOutputKind::Ephemeral => "ephemeral",
        PqOutputKind::Transparent => "transparent",
        PqOutputKind::PqTransparent => "pq_transparent",
        PqOutputKind::TransparentChange => "transparent_change",
        PqOutputKind::Shielded => "shielded",
        PqOutputKind::ShieldedPayment => "shielded_payment",
    }
}

pub(super) fn role_label(value: PqOutputRole) -> &'static str {
    match value {
        PqOutputRole::Intermediate => "intermediate",
        PqOutputRole::Recipient => "recipient",
        PqOutputRole::OwnAddressPayment => "own_address_payment",
        PqOutputRole::VerifiedReturn => "verified_return",
    }
}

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
    linked_tex: Option<PqLinkedTexJson>,
    outputs: Vec<PqOutputJson<'a>>,
}

/// Both fees of a linked TEX payment, so no reader derives one from the other.
#[derive(Serialize)]
struct PqLinkedTexJson {
    intermediate_zat: u64,
    transfer_fee_zat: u64,
    payment_fee_zat: u64,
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
            network: network_name(request.network()),
            account_commitment: HexBytes(account.as_bytes()),
            expiry_height: review.expiry_height(),
            input_kind: match review.spend() {
                PqSpend::PqCoins { .. } | PqSpend::LinkedTex { .. } => PQ_PURPOSE,
                PqSpend::MoveIn { .. } => super::pool(ReviewPool::Transparent),
            },
            input_zat: review.input_value(),
            action: action_label(action),
            headline_zat: review.headline_value(),
            recipient_count: review.recipient_count(),
            fee_zat: review.fee(),
            fee_above_standard: review.fee_above_standard(),
            change_index_unusual: review.change_index_unusual(),
            total_leaving_zat,
            kept_zat: review.kept_value(),
            linked_tex: review.linked_tex().map(|fees| PqLinkedTexJson {
                intermediate_zat: fees.intermediate(),
                transfer_fee_zat: fees.transfer_fee(),
                payment_fee_zat: fees.payment_fee(),
            }),
            outputs: review
                .outputs()
                .iter()
                .map(|output| PqOutputJson {
                    kind: kind_label(output.kind()),
                    address: output.address(),
                    amount_zat: output.value(),
                    role: role_label(output.role()),
                    headline: output.in_headline(action),
                })
                .collect(),
        },
    )?;
    Ok((json, total_leaving_zat))
}

/// Projects one independently verified post-quantum request and reads the
/// closed carrier back against those exact source facts before publication.
fn encode_single_round(
    request_id: RequestId,
    network: NetworkId,
    account_commitment: &vault_protocol::AccountCommitment,
    digest: RequestDigest,
    review: ReviewHash,
    projected_response_geometry: RoundResponseGeometryJson,
    content: PqContent<'_>,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    let source = RoundReviewJson {
        schema_version: SIGNING_REVIEW_SCHEMA_VERSION,
        profile: "signing_request",
        purpose: PQ_PURPOSE,
        operation_id: HexBytes(request_id.as_bytes()),
        request_digest: HexBytes(digest.as_bytes()),
        network: network_name(network),
        account_commitment: HexBytes(account_commitment.as_bytes()),
        member_count: 1,
        review_binding: HexBytes(review.as_bytes()),
        projected_response_geometry,
        content: &content,
    };
    let bytes = serialize_round_review_json(&source, MAX_OUTPUT_BYTES)?;
    #[cfg(test)]
    let bytes = mutate_round_projection_for_test(bytes);
    strict_pq_readback(&bytes, &source)?;
    Ok(bytes)
}

closed_json_object! {
struct StrictPqEnvelope {
    schema_version: u8,
    profile: String,
    purpose: String,
    operation_id: PrivateText,
    request_digest: PrivateText,
    network: String,
    account_commitment: PrivateText,
    member_count: u32,
    review_binding: PrivateText,
    projected_response_geometry: StrictRoundGeometry,
    content: StrictPqContent,
}
}

// Each private allocation erases independently, including a partially decoded
// object that fails a later field or duplicate/unknown-key check.
struct PrivateText(Zeroizing<String>);

impl<'de> Deserialize<'de> for PrivateText {
    fn deserialize<D: serde::Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        String::deserialize(deserializer).map(|text| Self(Zeroizing::new(text)))
    }
}

closed_json_object! {
struct StrictPqContent {
    network: String,
    account_commitment: PrivateText,
    expiry_height: u32,
    input_kind: String,
    input_zat: u64,
    action: String,
    headline_zat: u64,
    recipient_count: usize,
    fee_zat: u64,
    fee_above_standard: bool,
    change_index_unusual: bool,
    total_leaving_zat: u64,
    kept_zat: u64,
    // Present as null when absent: a missing key is not an absent record.
    #[serde(deserialize_with = "Option::deserialize")]
    linked_tex: Option<StrictPqLinkedTex>,
    outputs: Vec<StrictPqOutput>,
}
}

closed_json_object! {
struct StrictPqLinkedTex {
    intermediate_zat: u64,
    transfer_fee_zat: u64,
    payment_fee_zat: u64,
}
}

impl Drop for StrictPqLinkedTex {
    fn drop(&mut self) {
        self.intermediate_zat.zeroize();
        self.transfer_fee_zat.zeroize();
        self.payment_fee_zat.zeroize();
    }
}

impl Drop for StrictPqContent {
    fn drop(&mut self) {
        self.input_zat.zeroize();
        self.headline_zat.zeroize();
        self.fee_zat.zeroize();
        self.total_leaving_zat.zeroize();
        self.kept_zat.zeroize();
    }
}

closed_json_object! {
struct StrictPqOutput {
    kind: String,
    address: PrivateText,
    amount_zat: u64,
    role: String,
    headline: bool,
}
}

impl Drop for StrictPqOutput {
    fn drop(&mut self) {
        self.amount_zat.zeroize();
    }
}

fn exact_hex(actual: &str, expected: &[u8]) -> bool {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    actual.len() == expected.len() * 2
        && actual
            .as_bytes()
            .chunks_exact(2)
            .zip(expected)
            .all(|(pair, byte)| pair == [HEX[usize::from(byte >> 4)], HEX[usize::from(byte & 15)]])
}

fn strict_pq_readback(
    bytes: &[u8],
    source: &RoundReviewJson<&PqContent<'_>>,
) -> Result<(), VaultNativeStatus> {
    let actual: StrictPqEnvelope =
        serde_json::from_slice(bytes).map_err(|_| VaultNativeStatus::BindingMismatch)?;
    let content = &actual.content;
    let expected = source.content;
    let geometry = &actual.projected_response_geometry;
    let expected_geometry = &source.projected_response_geometry;
    if actual.schema_version != source.schema_version
        || actual.profile != source.profile
        || actual.purpose != source.purpose
        || !exact_hex(&actual.operation_id.0, source.operation_id.0)
        || !exact_hex(&actual.request_digest.0, source.request_digest.0)
        || actual.network != source.network
        || !exact_hex(&actual.account_commitment.0, source.account_commitment.0)
        || actual.member_count != 1
        || !exact_hex(&actual.review_binding.0, source.review_binding.0)
        || geometry.canonical_bytes != expected_geometry.canonical_bytes
        || geometry.fragment_count != expected_geometry.fragment_count
        || geometry.max_qr_side.is_some()
        || geometry.qr_payload_bytes.is_some()
        || geometry.canonical_bytes == 0
        || geometry.fragment_count == 0
        || content.network != expected.network
        || !exact_hex(&content.account_commitment.0, expected.account_commitment.0)
        || content.expiry_height != expected.expiry_height
        || content.input_kind != expected.input_kind
        || content.input_zat != expected.input_zat
        || content.action != expected.action
        || content.headline_zat != expected.headline_zat
        || content.recipient_count != expected.recipient_count
        || content.fee_zat != expected.fee_zat
        || content.fee_above_standard != expected.fee_above_standard
        || content.change_index_unusual != expected.change_index_unusual
        || content.total_leaving_zat != expected.total_leaving_zat
        || content.kept_zat != expected.kept_zat
        || match (&content.linked_tex, &expected.linked_tex) {
            (None, None) => false,
            (Some(actual), Some(expected)) => {
                actual.intermediate_zat != expected.intermediate_zat
                    || actual.transfer_fee_zat != expected.transfer_fee_zat
                    || actual.payment_fee_zat != expected.payment_fee_zat
            }
            _ => true,
        }
        || content.outputs.len() != expected.outputs.len()
        || content
            .outputs
            .iter()
            .zip(&expected.outputs)
            .any(|(actual, expected)| {
                actual.kind != expected.kind
                    || actual.address.0.as_str() != expected.address
                    || actual.amount_zat != expected.amount_zat
                    || actual.role != expected.role
                    || actual.headline != expected.headline
            })
    {
        return Err(VaultNativeStatus::BindingMismatch);
    }
    Ok(())
}
