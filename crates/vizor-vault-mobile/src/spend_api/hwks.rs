//! Borrow only independently rebuilt review facts. No notes, account keys,
//! approval tokens or host-provided labels enter the mobile review.
use super::*;
use vizor_vault_core::shielded_pq::ReviewedRequest;
use vizor_vault_store::native_operation::PreparedHwksRound;

#[derive(Serialize)]
struct Recipient<'a> {
    address: &'a str,
    amount_zat: u64,
    memo: Option<&'a str>,
}

#[derive(Serialize)]
struct Content<'a> {
    request_fingerprint: HexBytes<'a>,
    sighash: HexBytes<'a>,
    account: u32,
    expiry_height: u32,
    joinsplits: usize,
    input_zat: u64,
    fee_zat: u64,
    fee_warning: Option<&'static str>,
    total_leaving_zat: u64,
    response_size_is_upper_bound: bool,
    #[serde(flatten)]
    details: Details<'a>,
}

#[derive(Serialize)]
#[serde(untagged)]
enum Details<'a> {
    KeySwitch {
        self_upgrade_only: bool,
        moved_to_new_keys_zat: u64,
        external_outputs: Vec<Recipient<'a>>,
        funded_notes: usize,
        orchard_spends: usize,
        orchard_released_zat: u64,
        rule_min_fee_zat: u64,
    },
    PqShielded {
        #[serde(skip_serializing_if = "std::ops::Not::not")]
        hybrid_encrypted: bool,
        total_inputs: u16,
        funded_notes: usize,
        rule_min_fee_zat: u64,
        payment: Recipient<'a>,
        #[serde(skip_serializing_if = "<[u64]>::is_empty")]
        split_amounts_zat: &'a [u64],
        change_zat: u64,
    },
}

// The offline fee rule is a local reference. A positive, balanced fee may
// differ in either direction as network policy evolves.
fn fee_warning(fee: u64, standard: u64) -> Option<&'static str> {
    match fee.cmp(&standard) {
        std::cmp::Ordering::Less => Some("below_standard"),
        std::cmp::Ordering::Equal => None,
        std::cmp::Ordering::Greater => Some("above_standard"),
    }
}

pub(crate) fn encode_hwks_review(
    prepared: &PreparedHwksRound,
    canonical_bytes: usize,
    fragment_count: usize,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    let (purpose, content) = match prepared.review() {
        ReviewedRequest::KeySwitch(r) => {
            let s = r.summary();
            (
                KEY_SWITCH_PURPOSE,
                Content {
                    request_fingerprint: HexBytes(&s.request_id),
                    sighash: HexBytes(&s.sighash),
                    account: s.account,
                    expiry_height: s.expiry,
                    joinsplits: s.joinsplits,
                    input_zat: s.input_value,
                    fee_zat: s.fee,
                    fee_warning: fee_warning(s.fee, s.rule_min_fee),
                    total_leaving_zat: s.total_leaving_zat,
                    response_size_is_upper_bound: true,
                    details: Details::KeySwitch {
                        self_upgrade_only: s.self_upgrade_only,
                        moved_to_new_keys_zat: s.moved_to_new_keys_zat,
                        external_outputs: s
                            .external_outputs
                            .iter()
                            .map(|o| Recipient {
                                address: &o.address,
                                amount_zat: o.amount_zat,
                                memo: o.memo.as_deref(),
                            })
                            .collect(),
                        funded_notes: r.funded_notes(),
                        orchard_spends: s.orchard_spends,
                        orchard_released_zat: s.orchard_released_zat,
                        rule_min_fee_zat: s.rule_min_fee,
                    },
                },
            )
        }
        ReviewedRequest::PqShielded(r) => {
            let s = r.summary();
            (
                PQ_SHIELDED_PURPOSE,
                Content {
                    request_fingerprint: HexBytes(&s.request_id),
                    sighash: HexBytes(&s.sighash),
                    account: s.account,
                    expiry_height: s.expiry,
                    joinsplits: s.joinsplits,
                    input_zat: s.input_value,
                    fee_zat: s.fee,
                    fee_warning: fee_warning(s.fee, s.rule_min_fee),
                    total_leaving_zat: s.total_leaving_zat,
                    response_size_is_upper_bound: false,
                    details: Details::PqShielded {
                        hybrid_encrypted: s.hybrid_encrypted,
                        total_inputs: s.total_inputs,
                        funded_notes: r.funded_notes(),
                        rule_min_fee_zat: s.rule_min_fee,
                        payment: Recipient {
                            address: &s.recipient,
                            amount_zat: s.amount,
                            memo: s.memo.as_deref(),
                        },
                        split_amounts_zat: &s.split_amounts_zat,
                        change_zat: s.change,
                    },
                },
            )
        }
    };
    let request = prepared.request();
    serialize_round_review_json(
        &RoundReviewJson {
            schema_version: SIGNING_REVIEW_SCHEMA_VERSION,
            profile: "signing_request",
            purpose,
            operation_id: HexBytes(request.operation_id().as_bytes()),
            request_digest: HexBytes(request.round_digest().as_bytes()),
            network: network_name(request.network()),
            account_commitment: HexBytes(request.account_commitment().as_bytes()),
            member_count: 1,
            review_binding: HexBytes(prepared.binding().as_bytes()),
            projected_response_geometry: RoundResponseGeometryJson {
                canonical_bytes,
                fragment_count,
                max_qr_side: None,
                qr_payload_bytes: None,
            },
            content,
        },
        MAX_OUTPUT_BYTES,
    )
}
