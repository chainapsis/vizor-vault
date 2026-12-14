//! Signing-round review projection without flat request ownership.

use super::*;
use serde::{Deserialize, Serialize, Serializer, ser::SerializeSeq};
#[cfg(test)]
use serde_json::{Value, json};
use std::io::{self, Write};
#[cfg(test)]
use vault_core::spend::SpendPolicy;
use vault_core::{
    signing_round_verification::SigningRoundMemberChangeIndexReview,
    signing_round_verification::SigningRoundPoolReview,
    signing_round_verification::SigningRoundVerifiedIntermediate, spend::ActionCount,
    spend::AddressKind, spend::InputAuthorization, spend::OpaqueZeroOutputCount, spend::OutputRole,
    spend::PoolBalance, spend::ReceiverKind, spend::ReviewPool, spend::SignatureLocation,
    spend::SpendMemoKind, spend::SpendReview, spend::SpendScope,
    transparent_inputs::ReviewedTransparentInput, transparent_inputs::TransparentInputScope,
};

const MAX_REVIEW_JSON_BYTES: usize = 128 * 1024;
#[cfg(test)]
#[derive(Clone, Copy)]
pub(super) enum RoundProjectionTestFault {
    Reserve,
    Write,
}

#[cfg(test)]
thread_local! {
    static ROUND_PROJECTION_TEST_FAULT: std::cell::Cell<Option<RoundProjectionTestFault>> =
        const { std::cell::Cell::new(None) };
}

#[cfg(test)]
pub(super) fn fail_next_round_projection(fault: RoundProjectionTestFault) {
    ROUND_PROJECTION_TEST_FAULT.set(Some(fault));
}

// Mutate only the real serializer's output, immediately before its strict
// read-back. This hook cannot replace request validation or return a review.
#[cfg(test)]
type RoundProjectionMutation = Box<dyn FnOnce(&mut Value)>;

#[cfg(test)]
thread_local! {
    static ROUND_PROJECTION_MUTATION: std::cell::RefCell<Option<RoundProjectionMutation>> =
        const { std::cell::RefCell::new(None) };
}

#[cfg(test)]
pub(super) fn mutate_next_round_projection(mutation: RoundProjectionMutation) {
    ROUND_PROJECTION_MUTATION.with_borrow_mut(|slot| {
        assert!(slot.is_none(), "unconsumed projection mutation");
        *slot = Some(mutation);
    });
}

#[cfg(test)]
fn mutate_round_projection_for_test(mut bytes: Zeroizing<Vec<u8>>) -> Zeroizing<Vec<u8>> {
    if let Some(mutation) = ROUND_PROJECTION_MUTATION.with_borrow_mut(Option::take) {
        let mut value: Value = serde_json::from_slice(&bytes).unwrap();
        mutation(&mut value);
        *bytes = serde_json::to_vec(&value).unwrap();
    }
    bytes
}

fn pool(value: ReviewPool) -> &'static str {
    match value {
        ReviewPool::Transparent => "transparent",
        ReviewPool::Sapling => "sapling",
        ReviewPool::Orchard => "orchard",
        ReviewPool::Ironwood => "ironwood",
    }
}

fn authorization(value: InputAuthorization) -> &'static str {
    match value {
        InputAuthorization::Required => "required",
        InputAuthorization::PreauthorizedDummy => "preauthorized_dummy",
    }
}

fn output_role(value: OutputRole) -> &'static str {
    match value {
        OutputRole::ExternalPayment => "external_payment",
        OutputRole::OwnedExternalPayment => "owned_external_payment",
        OutputRole::OwnedInternal => "owned_internal",
    }
}

fn address_kind(value: AddressKind) -> &'static str {
    match value {
        AddressKind::Unified => "unified",
        AddressKind::Sapling => "sapling",
        AddressKind::Transparent => "transparent",
        AddressKind::Tex => "tex",
    }
}

fn receiver_kind(value: ReceiverKind) -> &'static str {
    match value {
        ReceiverKind::Transparent => "transparent",
        ReceiverKind::Sapling => "sapling",
        ReceiverKind::Orchard => "orchard",
    }
}

fn memo_kind(value: SpendMemoKind) -> &'static str {
    match value {
        SpendMemoKind::None => "none",
        SpendMemoKind::Empty => "empty",
        SpendMemoKind::Text => "text",
        SpendMemoKind::Arbitrary => "arbitrary",
    }
}

fn is_lower_hex(value: &str, exact_bytes: Option<usize>) -> bool {
    exact_bytes.is_none_or(|bytes| value.len() == bytes * 2)
        && value.len().is_multiple_of(2)
        && value
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
}

fn is_review_address_text(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= vault_core::MAX_REVIEW_ADDRESS_BYTES
        && value.bytes().all(|byte| (0x21..=0x7e).contains(&byte))
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
enum JsonNetwork {
    Mainnet,
    Testnet,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
enum JsonPool {
    Transparent,
    Sapling,
    Orchard,
    Ironwood,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
enum JsonAuthorization {
    Required,
    PreauthorizedDummy,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
enum JsonOutputRole {
    ExternalPayment,
    OwnedExternalPayment,
    OwnedInternal,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
enum JsonAddressKind {
    Unified,
    Sapling,
    Transparent,
    Tex,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
enum JsonReceiverKind {
    Transparent,
    Sapling,
    Orchard,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
enum JsonMemoKind {
    None,
    Empty,
    Text,
    Arbitrary,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
enum JsonScopeKind {
    Single,
}

fn json_pool_name(value: JsonPool) -> &'static str {
    match value {
        JsonPool::Transparent => "transparent",
        JsonPool::Sapling => "sapling",
        JsonPool::Orchard => "orchard",
        JsonPool::Ironwood => "ironwood",
    }
}

fn json_authorization_name(value: JsonAuthorization) -> &'static str {
    match value {
        JsonAuthorization::Required => "required",
        JsonAuthorization::PreauthorizedDummy => "preauthorized_dummy",
    }
}

fn json_output_role_name(value: JsonOutputRole) -> &'static str {
    match value {
        JsonOutputRole::ExternalPayment => "external_payment",
        JsonOutputRole::OwnedExternalPayment => "owned_external_payment",
        JsonOutputRole::OwnedInternal => "owned_internal",
    }
}

fn json_address_kind_name(value: JsonAddressKind) -> &'static str {
    match value {
        JsonAddressKind::Unified => "unified",
        JsonAddressKind::Sapling => "sapling",
        JsonAddressKind::Transparent => "transparent",
        JsonAddressKind::Tex => "tex",
    }
}

fn json_receiver_kind_name(value: JsonReceiverKind) -> &'static str {
    match value {
        JsonReceiverKind::Transparent => "transparent",
        JsonReceiverKind::Sapling => "sapling",
        JsonReceiverKind::Orchard => "orchard",
    }
}

fn json_memo_kind_name(value: JsonMemoKind) -> &'static str {
    match value {
        JsonMemoKind::None => "none",
        JsonMemoKind::Empty => "empty",
        JsonMemoKind::Text => "text",
        JsonMemoKind::Arbitrary => "arbitrary",
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct JsonScope {
    kind: JsonScopeKind,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct JsonInput {
    pool: JsonPool,
    action_index: u32,
    value_zat: u64,
    nullifier: String,
    randomized_key: String,
    authorization: JsonAuthorization,
    address_source: vault_core::spend::AddressSource,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct JsonOutput {
    pool: JsonPool,
    action_index: u32,
    role: JsonOutputRole,
    address_kind: JsonAddressKind,
    receiver_kind: JsonReceiverKind,
    address: String,
    receiver_hex: String,
    amount_zat: u64,
    memo_hex: Option<String>,
    memo_kind: JsonMemoKind,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct JsonOpaqueZeroOutputCount {
    pool: JsonPool,
    count: u32,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct JsonPoolBalance {
    pool: JsonPool,
    input_zat: u64,
    output_zat: u64,
    net_zat: i128,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct JsonSignature {
    pool: JsonPool,
    action_index: u32,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct JsonActionCount {
    pool: JsonPool,
    actions: u32,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct JsonResourceUsage {
    signer_pczt_bytes: u32,
    total_actions: u32,
    required_signatures: u32,
    review_cbor_bytes: u32,
}
struct HexBytes<'a>(&'a [u8]);

impl Serialize for HexBytes<'_> {
    fn serialize<S>(&self, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        let encoded_len = self
            .0
            .len()
            .checked_mul(2)
            .ok_or_else(|| serde::ser::Error::custom("hex length overflow"))?;
        let mut encoded = [0u8; 1024];
        let encoded = encoded
            .get_mut(..encoded_len)
            .ok_or_else(|| serde::ser::Error::custom("hex value exceeds review bound"))?;
        hex::encode_to_slice(self.0, &mut *encoded).map_err(serde::ser::Error::custom)?;
        let value = std::str::from_utf8(encoded).map_err(serde::ser::Error::custom)?;
        serializer.serialize_str(value)
    }
}

#[derive(Clone, Copy)]
struct OwnedHex32([u8; 32]);

impl Serialize for OwnedHex32 {
    fn serialize<S>(&self, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        HexBytes(&self.0).serialize(serializer)
    }
}

#[derive(Serialize)]
struct RoundScopeJson {
    kind: &'static str,
}

#[derive(Serialize)]
struct RoundInputJson<'a> {
    pool: &'static str,
    action_index: u32,
    value_zat: u64,
    nullifier: HexBytes<'a>,
    randomized_key: HexBytes<'a>,
    authorization: &'static str,
    address_source: &'static str,
}

struct RoundInputs<'a>(&'a [vault_core::spend::SpendInput]);

impl Serialize for RoundInputs<'_> {
    fn serialize<S>(&self, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        let mut sequence = serializer.serialize_seq(Some(self.0.len()))?;
        for value in self.0 {
            sequence.serialize_element(&RoundInputJson {
                pool: pool(value.pool),
                action_index: value.action_index,
                value_zat: value.value_zat,
                nullifier: HexBytes(&value.nullifier),
                randomized_key: HexBytes(&value.randomized_key),
                authorization: authorization(value.authorization),
                address_source: value.address_source.as_str(),
            })?;
        }
        sequence.end()
    }
}

#[derive(Serialize)]
struct RoundTransparentInputJson<'a> {
    action_index: u32,
    prevout_txid: HexBytes<'a>,
    prevout_index: u32,
    value_zat: u64,
    pubkey: HexBytes<'a>,
    scope: &'static str,
    child_index: u32,
    sighash_type: u8,
    sighash: HexBytes<'a>,
}

fn transparent_scope(value: TransparentInputScope) -> &'static str {
    match value {
        TransparentInputScope::External => "external",
        TransparentInputScope::Internal => "internal",
        TransparentInputScope::Ephemeral => "ephemeral",
    }
}

struct RoundTransparentInputs<'a>(&'a [ReviewedTransparentInput]);

impl Serialize for RoundTransparentInputs<'_> {
    fn serialize<S>(&self, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        let mut sequence = serializer.serialize_seq(Some(self.0.len()))?;
        for value in self.0 {
            sequence.serialize_element(&RoundTransparentInputJson {
                action_index: value.action_index,
                prevout_txid: HexBytes(&value.prevout_txid),
                prevout_index: value.prevout_index,
                value_zat: value.value_zat,
                pubkey: HexBytes(&value.pubkey),
                scope: transparent_scope(value.scope),
                child_index: value.child_index,
                sighash_type: value.sighash_type,
                sighash: HexBytes(&value.sighash),
            })?;
        }
        sequence.end()
    }
}

#[derive(Serialize)]
struct RoundOutputJson<'a> {
    pool: &'static str,
    action_index: u32,
    role: &'static str,
    address_kind: &'static str,
    receiver_kind: &'static str,
    address: &'a str,
    receiver_hex: HexBytes<'a>,
    amount_zat: u64,
    memo_hex: Option<HexBytes<'a>>,
    memo_kind: &'static str,
}

struct RoundOutputs<'a>(&'a [vault_core::spend::SpendOutput]);

impl Serialize for RoundOutputs<'_> {
    fn serialize<S>(&self, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        let mut sequence = serializer.serialize_seq(Some(self.0.len()))?;
        for value in self.0 {
            sequence.serialize_element(&RoundOutputJson {
                pool: pool(value.pool),
                action_index: value.action_index,
                role: output_role(value.role),
                address_kind: address_kind(value.address_kind),
                receiver_kind: receiver_kind(value.receiver_kind),
                address: &value.address,
                receiver_hex: HexBytes(&value.receiver),
                amount_zat: value.amount_zat,
                memo_hex: value.memo.as_deref().map(HexBytes),
                memo_kind: memo_kind(value.memo_kind),
            })?;
        }
        sequence.end()
    }
}

#[derive(Serialize)]
struct RoundPoolBalanceJson {
    pool: &'static str,
    input_zat: u64,
    output_zat: u64,
    net_zat: i128,
}

struct RoundPoolBalances<'a>(&'a [PoolBalance]);

impl Serialize for RoundPoolBalances<'_> {
    fn serialize<S>(&self, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        let mut sequence = serializer.serialize_seq(Some(self.0.len()))?;
        for value in self.0 {
            sequence.serialize_element(&RoundPoolBalanceJson {
                pool: pool(value.pool),
                input_zat: value.input_zat,
                output_zat: value.output_zat,
                net_zat: value.net_zat,
            })?;
        }
        sequence.end()
    }
}

#[derive(Serialize)]
struct RoundOpaqueZeroOutputCountJson {
    pool: &'static str,
    count: u32,
}

struct RoundOpaqueZeroOutputCounts<'a>(&'a [OpaqueZeroOutputCount]);

impl Serialize for RoundOpaqueZeroOutputCounts<'_> {
    fn serialize<S>(&self, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        let mut sequence = serializer.serialize_seq(Some(self.0.len()))?;
        for value in self.0 {
            sequence.serialize_element(&RoundOpaqueZeroOutputCountJson {
                pool: pool(value.pool),
                count: value.count,
            })?;
        }
        sequence.end()
    }
}

#[derive(Serialize)]
struct RoundSignatureJson {
    pool: &'static str,
    action_index: u32,
}

struct RoundSignatures<'a>(&'a [SignatureLocation]);

impl Serialize for RoundSignatures<'_> {
    fn serialize<S>(&self, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        let mut sequence = serializer.serialize_seq(Some(self.0.len()))?;
        for value in self.0 {
            sequence.serialize_element(&RoundSignatureJson {
                pool: pool(value.pool),
                action_index: value.action_index,
            })?;
        }
        sequence.end()
    }
}

#[derive(Serialize)]
struct RoundActionCountJson {
    pool: &'static str,
    actions: u32,
}

struct RoundActionCounts<'a>(&'a [ActionCount]);

impl Serialize for RoundActionCounts<'_> {
    fn serialize<S>(&self, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        let mut sequence = serializer.serialize_seq(Some(self.0.len()))?;
        for value in self.0 {
            sequence.serialize_element(&RoundActionCountJson {
                pool: pool(value.pool),
                actions: value.actions,
            })?;
        }
        sequence.end()
    }
}

#[derive(Serialize)]
struct RoundResourceUsageJson {
    signer_pczt_bytes: u32,
    total_actions: u32,
    required_signatures: u32,
    review_cbor_bytes: u32,
}

#[derive(Serialize)]
struct RoundMemberJson<'a> {
    #[serde(skip)]
    source: &'a SpendReview,
    schema_version: u8,
    request_id: HexBytes<'a>,
    request_digest: HexBytes<'a>,
    review_hash: OwnedHex32,
    network: &'static str,
    account_commitment: HexBytes<'a>,
    transaction_version: u32,
    consensus_branch_id: u32,
    expiry_height: u32,
    scope: RoundScopeJson,
    effect_hash: HexBytes<'a>,
    shielded_sighash: HexBytes<'a>,
    inputs: RoundInputs<'a>,
    transparent_inputs: RoundTransparentInputs<'a>,
    outputs: RoundOutputs<'a>,
    opaque_zero_outputs: RoundOpaqueZeroOutputCounts<'a>,
    pool_balances: RoundPoolBalances<'a>,
    fee_zat: u64,
    conventional_fee_zat: u64,
    fee_overpay_zat: u64,
    fee_above_standard: bool,
    change_index_unusual: bool,
    external_payment_zat: u64,
    external_debit_zat: u64,
    required_signatures: RoundSignatures<'a>,
    action_counts: RoundActionCounts<'a>,
    resource_usage: RoundResourceUsageJson,
}

impl<'a> RoundMemberJson<'a> {
    fn new(review: &'a SpendReview, review_hash: [u8; 32]) -> Self {
        Self {
            source: review,
            schema_version: review.schema_version,
            request_id: HexBytes(&review.request_id),
            request_digest: HexBytes(&review.request_digest),
            review_hash: OwnedHex32(review_hash),
            network: match review.network {
                vault_core::ReviewNetwork::Mainnet => "mainnet",
                vault_core::ReviewNetwork::Testnet => "testnet",
            },
            account_commitment: HexBytes(&review.account_commitment),
            transaction_version: review.transaction_version,
            consensus_branch_id: review.consensus_branch_id,
            expiry_height: review.expiry_height,
            scope: RoundScopeJson { kind: "single" },
            effect_hash: HexBytes(&review.effect_hash),
            shielded_sighash: HexBytes(&review.shielded_sighash),
            inputs: RoundInputs(&review.inputs),
            transparent_inputs: RoundTransparentInputs(&review.transparent_inputs),
            outputs: RoundOutputs(&review.outputs),
            opaque_zero_outputs: RoundOpaqueZeroOutputCounts(&review.opaque_zero_outputs),
            pool_balances: RoundPoolBalances(&review.pool_balances),
            fee_zat: review.fee_zat,
            conventional_fee_zat: review.conventional_fee_zat,
            fee_overpay_zat: review.fee_overpay_zat,
            fee_above_standard: review.fee_above_standard(),
            change_index_unusual: review.change_index_unusual,
            external_payment_zat: review.external_payment_zat,
            external_debit_zat: review.external_debit_zat,
            required_signatures: RoundSignatures(&review.required_signatures),
            action_counts: RoundActionCounts(&review.action_counts),
            resource_usage: RoundResourceUsageJson {
                signer_pczt_bytes: review.resource_usage.signer_pczt_bytes,
                total_actions: review.resource_usage.total_actions,
                required_signatures: review.resource_usage.required_signatures,
                review_cbor_bytes: review.resource_usage.review_cbor_bytes,
            },
        }
    }
}

#[derive(Serialize)]
struct RoundMemberEnvelope<'a> {
    global_ordinal: u32,
    change_index_unusual: bool,
    review: RoundMemberJson<'a>,
}

#[derive(Clone, Copy)]
struct DecimalI128(i128);

impl Serialize for DecimalI128 {
    fn serialize<S>(&self, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        let negative = self.0.is_negative();
        let mut value = self.0.unsigned_abs();
        let mut bytes = [0u8; 40];
        let mut cursor = bytes.len();
        loop {
            cursor -= 1;
            bytes[cursor] = b'0' + u8::try_from(value % 10).expect("decimal digit");
            value /= 10;
            if value == 0 {
                break;
            }
        }
        if negative {
            cursor -= 1;
            bytes[cursor] = b'-';
        }
        serializer.serialize_str(std::str::from_utf8(&bytes[cursor..]).expect("decimal is ASCII"))
    }
}

#[derive(Serialize)]
struct RoundAggregatePoolJson {
    pool: &'static str,
    input_zat: u64,
    owned_output_zat: u64,
    external_output_zat: u64,
    net_zat: DecimalI128,
}

struct RoundAggregatePools<'a>(&'a [SigningRoundPoolReview]);

impl Serialize for RoundAggregatePools<'_> {
    fn serialize<S>(&self, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        let mut sequence = serializer.serialize_seq(Some(self.0.len()))?;
        for value in self.0 {
            sequence.serialize_element(&RoundAggregatePoolJson {
                pool: match value.pool() {
                    vault_protocol::PoolId::Transparent => "transparent",
                    vault_protocol::PoolId::Sapling => "sapling",
                    vault_protocol::PoolId::Orchard => "orchard",
                    vault_protocol::PoolId::Ironwood => "ironwood",
                },
                input_zat: value.input_zat(),
                owned_output_zat: value.owned_output_zat(),
                external_output_zat: value.external_output_zat(),
                net_zat: DecimalI128(value.net_zat()),
            })?;
        }
        sequence.end()
    }
}

#[derive(Serialize)]
struct RoundIntermediateJson {
    parent_ordinal: u32,
    pool: &'static str,
    action_index: u32,
    value_zat: u64,
}

struct RoundIntermediates<'a>(&'a [SigningRoundVerifiedIntermediate]);

impl Serialize for RoundIntermediates<'_> {
    fn serialize<S>(&self, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        let mut sequence = serializer.serialize_seq(Some(self.0.len()))?;
        for value in self.0 {
            sequence.serialize_element(&RoundIntermediateJson {
                parent_ordinal: value.parent_ordinal(),
                pool: match value.pool() {
                    vault_protocol::PoolId::Transparent => "transparent",
                    vault_protocol::PoolId::Sapling => "sapling",
                    vault_protocol::PoolId::Orchard => "orchard",
                    vault_protocol::PoolId::Ironwood => "ironwood",
                },
                action_index: value.action_index(),
                value_zat: value.value_zat(),
            })?;
        }
        sequence.end()
    }
}

#[derive(Serialize)]
struct RoundResponseGeometryJson {
    canonical_bytes: usize,
    fragment_count: usize,
    max_qr_side: Option<usize>,
    qr_payload_bytes: Option<usize>,
}

#[derive(Serialize)]
struct RoundReviewJson<'a, C: Serialize> {
    schema_version: u8,
    profile: &'static str,
    purpose: &'static str,
    operation_id: HexBytes<'a>,
    manifest_digest: HexBytes<'a>,
    round_index: u32,
    #[serde(rename = "roundCount")]
    round_count: usize,
    first_ordinal: u32,
    end_ordinal: u32,
    expected_prefix_digest: Option<HexBytes<'a>>,
    projected_prefix_digest: HexBytes<'a>,
    final_round: bool,
    review_binding: HexBytes<'a>,
    projected_response_geometry: RoundResponseGeometryJson,
    content: C,
}

#[derive(Serialize)]
struct RoundPaymentContent<'a> {
    fee_zat: u64,
    fee_above_standard: bool,
    change_index_unusual: bool,
    total_leaving_zat: u64,
    pools: RoundAggregatePools<'a>,
    verified_intermediates: RoundIntermediates<'a>,
    members: &'a [RoundMemberEnvelope<'a>],
}

pub(super) struct RoundReviewProjectionFacts<'a> {
    pub voting: Option<&'a vault_core::signing_round_verification::SigningRoundVotingReview>,
    pub operation_id: &'a [u8; 32],
    pub manifest_digest: &'a [u8; 32],
    pub round_index: u32,
    pub round_count: usize,
    pub first_ordinal: u32,
    pub end_ordinal: u32,
    pub expected_prefix_digest: Option<&'a [u8; 32]>,
    pub projected_prefix_digest: &'a [u8; 32],
    pub final_round: bool,
    pub review_binding: &'a [u8; 32],
    pub fee_zat: u64,
    pub change_index_unusual: bool,
    pub member_change_index_reviews: &'a [SigningRoundMemberChangeIndexReview],
    pub total_leaving_zat: u64,
    pub projected_response_canonical_bytes: usize,
    pub projected_response_fragment_count: usize,
    pub pools: &'a [SigningRoundPoolReview],
    pub verified_intermediates: &'a [SigningRoundVerifiedIntermediate],
}

struct CountingWriter {
    len: usize,
    cap: usize,
}

impl Write for CountingWriter {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        let next = self
            .len
            .checked_add(bytes.len())
            .ok_or_else(|| io::Error::other("round review length overflow"))?;
        if next > self.cap {
            return Err(io::Error::other("round review limit"));
        }
        self.len = next;
        Ok(bytes.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

struct CappedReviewWriter<'a> {
    bytes: &'a mut Vec<u8>,
    cap: usize,
}

impl Write for CappedReviewWriter<'_> {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        let next = self
            .bytes
            .len()
            .checked_add(bytes.len())
            .ok_or_else(|| io::Error::other("round review length overflow"))?;
        if next > self.cap || next > self.bytes.capacity() {
            return Err(io::Error::other("round review limit"));
        }
        self.bytes.extend_from_slice(bytes);
        Ok(bytes.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

fn round_projection_preflight(review: &SpendReview) -> Result<(), VaultNativeStatus> {
    if review.schema_version != 3 || !matches!(review.scope, SpendScope::Single) {
        return Err(VaultNativeStatus::BindingMismatch);
    }
    for fixed in [32usize; 7] {
        fixed
            .checked_mul(2)
            .ok_or(VaultNativeStatus::ResourceLimit)?;
    }
    for input in &review.inputs {
        input
            .nullifier
            .len()
            .checked_mul(2)
            .and_then(|value| value.checked_add(input.randomized_key.len().checked_mul(2)?))
            .ok_or(VaultNativeStatus::ResourceLimit)?;
    }
    for input in &review.transparent_inputs {
        input
            .prevout_txid
            .len()
            .checked_mul(2)
            .and_then(|value| value.checked_add(input.pubkey.len().checked_mul(2)?))
            .and_then(|value| value.checked_add(input.sighash.len().checked_mul(2)?))
            .ok_or(VaultNativeStatus::ResourceLimit)?;
    }
    for output in &review.outputs {
        output
            .address
            .len()
            .checked_add(0)
            .and_then(|value| value.checked_add(output.receiver.len().checked_mul(2)?))
            .and_then(|value| {
                value.checked_add(
                    output
                        .memo
                        .as_ref()
                        .map_or(Some(0), |memo| memo.len().checked_mul(2))?,
                )
            })
            .ok_or(VaultNativeStatus::ResourceLimit)?;
    }
    review
        .inputs
        .len()
        .checked_add(review.transparent_inputs.len())
        .and_then(|value| value.checked_add(review.outputs.len()))
        .and_then(|value| value.checked_add(review.pool_balances.len()))
        .and_then(|value| value.checked_add(review.required_signatures.len()))
        .and_then(|value| value.checked_add(review.action_counts.len()))
        .ok_or(VaultNativeStatus::ResourceLimit)?;
    Ok(())
}

fn serialize_round_review_json(
    wrapper: &impl Serialize,
    cap: usize,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    let mut counter = CountingWriter { len: 0, cap };
    serde_json::to_writer(&mut counter, wrapper).map_err(|_| VaultNativeStatus::ResponseLimit)?;
    if counter.len == 0 {
        return Err(VaultNativeStatus::Internal);
    }
    #[cfg(test)]
    let fault = ROUND_PROJECTION_TEST_FAULT.take();
    #[cfg(test)]
    if matches!(fault, Some(RoundProjectionTestFault::Reserve)) {
        return Err(VaultNativeStatus::ResourceLimit);
    }
    let mut bytes = Zeroizing::new(Vec::new());
    bytes
        .try_reserve_exact(counter.len)
        .map_err(|_| VaultNativeStatus::ResourceLimit)?;
    serde_json::to_writer(
        CappedReviewWriter {
            bytes: &mut bytes,
            #[cfg(test)]
            cap: if matches!(fault, Some(RoundProjectionTestFault::Write)) {
                counter.len.saturating_sub(1)
            } else {
                counter.len
            },
            #[cfg(not(test))]
            cap: counter.len,
        },
        wrapper,
    )
    .map_err(|_| VaultNativeStatus::ResponseLimit)?;
    if bytes.len() != counter.len {
        return Err(VaultNativeStatus::Internal);
    }
    Ok(bytes)
}

pub(super) fn encode_round_review_json<'a>(
    facts: RoundReviewProjectionFacts<'a>,
    members: impl ExactSizeIterator<
        Item = (
            u32,
            vault_core::signing_round_verification::SigningMemberReview<'a>,
            vault_protocol::ReviewHash,
        ),
    >,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    encode_round_review_json_with_cap(facts, members, MAX_OUTPUT_BYTES)
}

fn encode_round_review_json_with_cap<'a>(
    facts: RoundReviewProjectionFacts<'a>,
    members: impl ExactSizeIterator<
        Item = (
            u32,
            vault_core::signing_round_verification::SigningMemberReview<'a>,
            vault_protocol::ReviewHash,
        ),
    >,
    output_cap: usize,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    if facts.voting.is_some() {
        return encode_voting_round_review_json(facts, members, output_cap);
    }
    let member_count = members.len();
    if member_count == 0
        || member_count
            .checked_mul(std::mem::size_of::<RoundMemberEnvelope<'a>>())
            .is_none_or(|bytes| bytes > MAX_OUTPUT_BYTES)
    {
        return Err(VaultNativeStatus::ResponseLimit);
    }
    let mut projected = Vec::new();
    projected
        .try_reserve_exact(member_count)
        .map_err(|_| VaultNativeStatus::ResourceLimit)?;
    for (ordinal, review, hash) in members {
        let vault_core::signing_round_verification::SigningMemberReview::Payment(review) = review
        else {
            return Err(VaultNativeStatus::BindingMismatch);
        };
        round_projection_preflight(review)?;
        let mut terminal_facts = facts
            .member_change_index_reviews
            .iter()
            .filter(|fact| fact.global_ordinal() == ordinal);
        let terminal_fact = terminal_facts
            .next()
            .ok_or(VaultNativeStatus::BindingMismatch)?;
        if terminal_facts.next().is_some() {
            return Err(VaultNativeStatus::BindingMismatch);
        }
        let member = RoundMemberEnvelope {
            global_ordinal: ordinal,
            change_index_unusual: terminal_fact.unusual(),
            review: RoundMemberJson::new(review, *hash.as_bytes()),
        };
        let mut counter = CountingWriter {
            len: 0,
            cap: MAX_REVIEW_JSON_BYTES,
        };
        serde_json::to_writer(&mut counter, &member)
            .map_err(|_| VaultNativeStatus::ResponseLimit)?;
        projected.push(member);
    }
    let wrapper = RoundReviewJson {
        schema_version: 2,
        profile: "signing_round_v1",
        purpose: "payment",
        operation_id: HexBytes(facts.operation_id),
        manifest_digest: HexBytes(facts.manifest_digest),
        round_index: facts.round_index,
        round_count: facts.round_count,
        first_ordinal: facts.first_ordinal,
        end_ordinal: facts.end_ordinal,
        expected_prefix_digest: facts.expected_prefix_digest.map(|value| HexBytes(value)),
        projected_prefix_digest: HexBytes(facts.projected_prefix_digest),
        final_round: facts.final_round,
        review_binding: HexBytes(facts.review_binding),
        projected_response_geometry: RoundResponseGeometryJson {
            canonical_bytes: facts.projected_response_canonical_bytes,
            fragment_count: facts.projected_response_fragment_count,
            max_qr_side: None,
            qr_payload_bytes: None,
        },
        content: RoundPaymentContent {
            fee_zat: facts.fee_zat,
            fee_above_standard: projected
                .iter()
                .any(|member| member.review.fee_above_standard),
            change_index_unusual: facts.change_index_unusual,
            total_leaving_zat: facts.total_leaving_zat,
            pools: RoundAggregatePools(facts.pools),
            verified_intermediates: RoundIntermediates(facts.verified_intermediates),
            members: &projected,
        },
    };
    let bytes = serialize_round_review_json(&wrapper, output_cap)?;
    #[cfg(test)]
    let bytes = mutate_round_projection_for_test(bytes);
    strict_round_review_json(&bytes, &projected, &facts)?;
    Ok(bytes)
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct StrictRoundTransparentInput {
    action_index: u32,
    prevout_txid: String,
    prevout_index: u32,
    value_zat: u64,
    pubkey: String,
    scope: String,
    child_index: u32,
    sighash_type: u8,
    sighash: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct StrictRoundMember {
    schema_version: u8,
    request_id: String,
    request_digest: String,
    review_hash: String,
    network: JsonNetwork,
    account_commitment: String,
    transaction_version: u32,
    consensus_branch_id: u32,
    expiry_height: u32,
    scope: JsonScope,
    effect_hash: String,
    shielded_sighash: String,
    inputs: Vec<JsonInput>,
    transparent_inputs: Vec<StrictRoundTransparentInput>,
    outputs: Vec<JsonOutput>,
    opaque_zero_outputs: Vec<JsonOpaqueZeroOutputCount>,
    pool_balances: Vec<JsonPoolBalance>,
    fee_zat: u64,
    conventional_fee_zat: u64,
    fee_overpay_zat: u64,
    fee_above_standard: bool,
    change_index_unusual: bool,
    external_payment_zat: u64,
    external_debit_zat: u64,
    required_signatures: Vec<JsonSignature>,
    action_counts: Vec<JsonActionCount>,
    resource_usage: JsonResourceUsage,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct StrictRoundMemberEnvelope {
    global_ordinal: u32,
    change_index_unusual: bool,
    review: StrictRoundMember,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct StrictRoundGeometry {
    canonical_bytes: usize,
    fragment_count: usize,
    #[serde(deserialize_with = "required_nullable")]
    max_qr_side: Option<usize>,
    #[serde(deserialize_with = "required_nullable")]
    qr_payload_bytes: Option<usize>,
}

// These keys belong to the closed producer schema even when their value is
// null. Plain Option fields otherwise silently accept a missing key as None.
fn required_nullable<'de, D, T>(deserializer: D) -> Result<Option<T>, D::Error>
where
    D: serde::Deserializer<'de>,
    T: Deserialize<'de>,
{
    Option::<T>::deserialize(deserializer)
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct StrictRoundPool {
    pool: JsonPool,
    input_zat: u64,
    owned_output_zat: u64,
    external_output_zat: u64,
    net_zat: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct StrictRoundIntermediate {
    parent_ordinal: u32,
    pool: JsonPool,
    action_index: u32,
    value_zat: u64,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct StrictRoundEnvelope {
    schema_version: u8,
    profile: String,
    purpose: String,
    operation_id: String,
    manifest_digest: String,
    round_index: u32,
    #[serde(rename = "roundCount")]
    round_count: usize,
    first_ordinal: u32,
    end_ordinal: u32,
    #[serde(deserialize_with = "required_nullable")]
    expected_prefix_digest: Option<String>,
    projected_prefix_digest: String,
    final_round: bool,
    review_binding: String,
    projected_response_geometry: StrictRoundGeometry,
    content: serde_json::Value,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct StrictPaymentContent {
    fee_zat: u64,
    fee_above_standard: bool,
    change_index_unusual: bool,
    total_leaving_zat: u64,
    pools: Vec<StrictRoundPool>,
    verified_intermediates: Vec<StrictRoundIntermediate>,
    members: Vec<StrictRoundMemberEnvelope>,
}

fn decode_round_envelope(
    bytes: &[u8],
    facts: &RoundReviewProjectionFacts<'_>,
    purpose: &str,
) -> Result<StrictRoundEnvelope, VaultNativeStatus> {
    let value: StrictRoundEnvelope =
        serde_json::from_slice(bytes).map_err(|_| VaultNativeStatus::BindingMismatch)?;
    if value.schema_version != 2
        || value.profile != "signing_round_v1"
        || value.purpose != purpose
        || value.operation_id != hex::encode(facts.operation_id)
        || value.manifest_digest != hex::encode(facts.manifest_digest)
        || value.round_index != facts.round_index
        || value.round_count != facts.round_count
        || usize::try_from(value.round_index)
            .ok()
            .is_none_or(|index| index >= value.round_count)
        || value.first_ordinal != facts.first_ordinal
        || value.end_ordinal != facts.end_ordinal
        || value.expected_prefix_digest != facts.expected_prefix_digest.map(hex::encode)
        || value.projected_prefix_digest != hex::encode(facts.projected_prefix_digest)
        || value.final_round != facts.final_round
        || value.final_round
            != usize::try_from(value.round_index)
                .ok()
                .and_then(|index| index.checked_add(1))
                .is_some_and(|next| next == value.round_count)
        || value.review_binding != hex::encode(facts.review_binding)
        || value.projected_response_geometry.canonical_bytes
            != facts.projected_response_canonical_bytes
        || value.projected_response_geometry.fragment_count
            != facts.projected_response_fragment_count
        || value.projected_response_geometry.max_qr_side.is_some()
        || value.projected_response_geometry.qr_payload_bytes.is_some()
        || value
            .end_ordinal
            .checked_sub(value.first_ordinal)
            .is_none_or(|count| count == 0 || count > 64)
        || facts.projected_response_canonical_bytes == 0
        || facts.projected_response_fragment_count == 0
    {
        return Err(VaultNativeStatus::BindingMismatch);
    }
    Ok(value)
}

#[cfg(test)]
pub(super) fn assert_continuation_projection_prefix_contract(
    bytes: &[u8],
    facts: &RoundReviewProjectionFacts<'_>,
) {
    assert!(facts.expected_prefix_digest.is_some());
    assert!(decode_round_envelope(bytes, facts, "payment").is_ok());
    for field in ["expected_prefix_digest", "projected_prefix_digest"] {
        let mut value: serde_json::Value = serde_json::from_slice(bytes).unwrap();
        let original = value[field].as_str().unwrap();
        let first = if original.starts_with('0') { "1" } else { "0" };
        value[field] = serde_json::json!(format!("{first}{}", &original[1..]));
        assert!(
            matches!(
                decode_round_envelope(&serde_json::to_vec(&value).unwrap(), facts, "payment"),
                Err(VaultNativeStatus::BindingMismatch)
            ),
            "{field}"
        );
    }
}

#[path = "spend_api/pq_transparent.rs"]
mod pq_transparent;
#[path = "spend_api/voting.rs"]
mod voting;
pub(super) use pq_transparent::encode_pq_transparent_review_json;
use voting::encode_voting_round_review_json;

fn strict_round_review_json(
    bytes: &[u8],
    expected_members: &[RoundMemberEnvelope<'_>],
    facts: &RoundReviewProjectionFacts<'_>,
) -> Result<(), VaultNativeStatus> {
    let mut value = decode_round_envelope(bytes, facts, "payment")?;
    let content: StrictPaymentContent = serde_json::from_value(std::mem::take(&mut value.content))
        .map_err(|_| VaultNativeStatus::BindingMismatch)?;
    if value.schema_version != 2
        || value.profile != "signing_round_v1"
        || content.members.len() != expected_members.len()
        || value
            .end_ordinal
            .checked_sub(value.first_ordinal)
            .and_then(|count| usize::try_from(count).ok())
            != Some(content.members.len())
        || content.pools.len() != facts.pools.len()
        || content.verified_intermediates.len() != facts.verified_intermediates.len()
        || !is_lower_hex(&value.operation_id, Some(32))
        || !is_lower_hex(&value.manifest_digest, Some(32))
        || !is_lower_hex(&value.projected_prefix_digest, Some(32))
        || !is_lower_hex(&value.review_binding, Some(32))
        || value
            .expected_prefix_digest
            .as_deref()
            .is_some_and(|digest| !is_lower_hex(digest, Some(32)))
        || value.operation_id != hex::encode(facts.operation_id)
        || value.manifest_digest != hex::encode(facts.manifest_digest)
        || value.round_index != facts.round_index
        || value.first_ordinal != facts.first_ordinal
        || value.end_ordinal != facts.end_ordinal
        || value.expected_prefix_digest != facts.expected_prefix_digest.map(hex::encode)
        || value.projected_prefix_digest != hex::encode(facts.projected_prefix_digest)
        || value.final_round != facts.final_round
        || value.review_binding != hex::encode(facts.review_binding)
        || content.fee_zat != facts.fee_zat
        || content.fee_above_standard
            != expected_members
                .iter()
                .any(|member| member.review.fee_above_standard)
        || content.change_index_unusual != facts.change_index_unusual
        || content.change_index_unusual
            != expected_members
                .iter()
                .any(|member| member.change_index_unusual)
        || content.total_leaving_zat != facts.total_leaving_zat
        || value.projected_response_geometry.canonical_bytes
            != facts.projected_response_canonical_bytes
        || value.projected_response_geometry.fragment_count
            != facts.projected_response_fragment_count
        || value.projected_response_geometry.max_qr_side.is_some()
        || value.projected_response_geometry.qr_payload_bytes.is_some()
        || facts.projected_response_canonical_bytes == 0
        || facts.projected_response_fragment_count == 0
    {
        return Err(VaultNativeStatus::BindingMismatch);
    }
    for (actual, expected) in content.pools.iter().zip(facts.pools) {
        let expected_pool = match expected.pool() {
            vault_protocol::PoolId::Transparent => JsonPool::Transparent,
            vault_protocol::PoolId::Sapling => JsonPool::Sapling,
            vault_protocol::PoolId::Orchard => JsonPool::Orchard,
            vault_protocol::PoolId::Ironwood => JsonPool::Ironwood,
        };
        if actual.pool != expected_pool
            || actual.input_zat != expected.input_zat()
            || actual.owned_output_zat != expected.owned_output_zat()
            || actual.external_output_zat != expected.external_output_zat()
            || actual.net_zat != expected.net_zat().to_string()
        {
            return Err(VaultNativeStatus::BindingMismatch);
        }
    }
    for (actual, expected) in content
        .verified_intermediates
        .iter()
        .zip(facts.verified_intermediates)
    {
        let expected_pool = match expected.pool() {
            vault_protocol::PoolId::Transparent => JsonPool::Transparent,
            vault_protocol::PoolId::Sapling => JsonPool::Sapling,
            vault_protocol::PoolId::Orchard => JsonPool::Orchard,
            vault_protocol::PoolId::Ironwood => JsonPool::Ironwood,
        };
        if actual.parent_ordinal != expected.parent_ordinal()
            || actual.pool != expected_pool
            || actual.action_index != expected.action_index()
            || actual.value_zat != expected.value_zat()
        {
            return Err(VaultNativeStatus::BindingMismatch);
        }
    }
    for (index, envelope) in content.members.iter().enumerate() {
        let expected_projection = &expected_members[index];
        let expected = expected_projection.review.source;
        let expected_ordinal = expected_projection.global_ordinal;
        let member = &envelope.review;
        let action_total = member
            .action_counts
            .iter()
            .try_fold(0u32, |total, item| total.checked_add(item.actions));
        let fee_matches = member.fee_overpay_zat
            == member.fee_zat.saturating_sub(member.conventional_fee_zat)
            && member.fee_above_standard == expected_projection.review.fee_above_standard;
        let opaque_zero_outputs_match = member.opaque_zero_outputs.len()
            == expected.opaque_zero_outputs.len()
            && member
                .opaque_zero_outputs
                .iter()
                .zip(&expected.opaque_zero_outputs)
                .all(|(actual, expected)| {
                    actual.pool
                        == match expected.pool {
                            ReviewPool::Transparent => JsonPool::Transparent,
                            ReviewPool::Sapling => JsonPool::Sapling,
                            ReviewPool::Orchard => JsonPool::Orchard,
                            ReviewPool::Ironwood => JsonPool::Ironwood,
                        }
                        && actual.count == expected.count
                });
        if envelope.global_ordinal != expected_ordinal
            || envelope.change_index_unusual != expected_projection.change_index_unusual
            || u32::try_from(index)
                .ok()
                .and_then(|offset| value.first_ordinal.checked_add(offset))
                != Some(envelope.global_ordinal)
            || member.schema_version != 3
            || member.network
                != match expected.network {
                    vault_core::ReviewNetwork::Mainnet => JsonNetwork::Mainnet,
                    vault_core::ReviewNetwork::Testnet => JsonNetwork::Testnet,
                }
            || member.request_id != hex::encode(expected.request_id)
            || member.request_digest != hex::encode(expected.request_digest)
            || member.review_hash != hex::encode(expected_projection.review.review_hash.0)
            || member.account_commitment != hex::encode(expected.account_commitment)
            || member.effect_hash != hex::encode(expected.effect_hash)
            || member.shielded_sighash != hex::encode(expected.shielded_sighash)
            || member.transaction_version != expected.transaction_version
            || member.consensus_branch_id != expected.consensus_branch_id
            || member.expiry_height != expected.expiry_height
            || member.fee_zat != expected.fee_zat
            || member.conventional_fee_zat != expected.conventional_fee_zat
            || member.fee_overpay_zat != expected.fee_overpay_zat
            || member.fee_above_standard != expected_projection.review.fee_above_standard
            || member.change_index_unusual != expected.change_index_unusual
            || member.external_payment_zat != expected.external_payment_zat
            || member.external_debit_zat != expected.external_debit_zat
            || member.inputs.len() != expected.inputs.len()
            || member.transparent_inputs.len() != expected.transparent_inputs.len()
            || member.outputs.len() != expected.outputs.len()
            || !opaque_zero_outputs_match
            || member.pool_balances.len() != expected.pool_balances.len()
            || member.required_signatures.len() != expected.required_signatures.len()
            || member.action_counts.len() != expected.action_counts.len()
            || member.resource_usage.signer_pczt_bytes != expected.resource_usage.signer_pczt_bytes
            || member.resource_usage.total_actions != expected.resource_usage.total_actions
            || member.resource_usage.required_signatures
                != expected.resource_usage.required_signatures
            || member.resource_usage.review_cbor_bytes != expected.resource_usage.review_cbor_bytes
            || !matches!(member.scope.kind, JsonScopeKind::Single)
            || !matches!(member.transaction_version, 5 | 6)
            || !is_lower_hex(&member.request_id, Some(32))
            || !is_lower_hex(&member.request_digest, Some(32))
            || !is_lower_hex(&member.review_hash, Some(32))
            || !is_lower_hex(&member.account_commitment, Some(32))
            || !is_lower_hex(&member.effect_hash, Some(32))
            || !is_lower_hex(&member.shielded_sighash, Some(32))
            || !fee_matches
            || member.external_debit_zat
                > member.external_payment_zat.saturating_add(member.fee_zat)
            || action_total != Some(member.resource_usage.total_actions)
            || usize::try_from(member.resource_usage.required_signatures).ok()
                != Some(member.required_signatures.len())
            || member.resource_usage.signer_pczt_bytes == 0
            || member.resource_usage.review_cbor_bytes == 0
            || member.inputs.iter().any(|input| {
                !is_lower_hex(&input.nullifier, Some(32))
                    || !is_lower_hex(&input.randomized_key, Some(32))
                    || (input.address_source != vault_core::spend::AddressSource::Standard
                        && (!matches!(input.pool, JsonPool::Ironwood)
                            || !matches!(input.authorization, JsonAuthorization::Required)))
            })
            || member
                .inputs
                .iter()
                .zip(&expected.inputs)
                .any(|(input, expected)| {
                    json_pool_name(input.pool) != pool(expected.pool)
                        || input.action_index != expected.action_index
                        || input.value_zat != expected.value_zat
                        || input.nullifier != hex::encode(expected.nullifier)
                        || input.randomized_key != hex::encode(expected.randomized_key)
                        || input.address_source != expected.address_source
                        || json_authorization_name(input.authorization)
                            != authorization(expected.authorization)
                })
            || member.outputs.iter().any(|output| {
                !is_review_address_text(&output.address)
                    || output.receiver_hex.is_empty()
                    || !is_lower_hex(&output.receiver_hex, None)
                    || output
                        .memo_hex
                        .as_deref()
                        .is_some_and(|memo| !is_lower_hex(memo, None))
            })
            || member
                .outputs
                .iter()
                .zip(&expected.outputs)
                .any(|(output, expected)| {
                    json_pool_name(output.pool) != pool(expected.pool)
                        || output.action_index != expected.action_index
                        || json_output_role_name(output.role) != output_role(expected.role)
                        || json_address_kind_name(output.address_kind)
                            != address_kind(expected.address_kind)
                        || json_receiver_kind_name(output.receiver_kind)
                            != receiver_kind(expected.receiver_kind)
                        || output.address != expected.address
                        || output.receiver_hex != hex::encode(&expected.receiver)
                        || output.amount_zat != expected.amount_zat
                        || output.memo_hex.as_deref()
                            != expected.memo.as_deref().map(hex::encode).as_deref()
                        || json_memo_kind_name(output.memo_kind) != memo_kind(expected.memo_kind)
                })
            || member
                .pool_balances
                .iter()
                .zip(&expected.pool_balances)
                .any(|(balance, expected)| {
                    json_pool_name(balance.pool) != pool(expected.pool)
                        || balance.input_zat != expected.input_zat
                        || balance.output_zat != expected.output_zat
                        || balance.net_zat != expected.net_zat
                })
            || member
                .required_signatures
                .iter()
                .zip(&expected.required_signatures)
                .any(|(signature, expected)| {
                    json_pool_name(signature.pool) != pool(expected.pool)
                        || signature.action_index != expected.action_index
                })
            || member
                .action_counts
                .iter()
                .zip(&expected.action_counts)
                .any(|(count, expected)| {
                    json_pool_name(count.pool) != pool(expected.pool)
                        || count.actions != expected.actions
                })
            || member.transparent_inputs.iter().any(|input| {
                !is_lower_hex(&input.prevout_txid, Some(32))
                    || !is_lower_hex(&input.pubkey, Some(33))
                    || !is_lower_hex(&input.sighash, Some(32))
                    || !matches!(input.scope.as_str(), "external" | "internal" | "ephemeral")
            })
            || member
                .transparent_inputs
                .iter()
                .zip(&expected.transparent_inputs)
                .any(|(input, expected)| {
                    input.action_index != expected.action_index
                        || input.prevout_txid != hex::encode(expected.prevout_txid)
                        || input.prevout_index != expected.prevout_index
                        || input.value_zat != expected.value_zat
                        || input.pubkey != hex::encode(expected.pubkey)
                        || input.scope != transparent_scope(expected.scope)
                        || input.child_index != expected.child_index
                        || input.sighash_type != expected.sighash_type
                        || input.sighash != hex::encode(expected.sighash)
                })
        {
            return Err(VaultNativeStatus::BindingMismatch);
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use vault_protocol::{Message, ReviewHash};
    use vault_store::native_vault::{VaultDraft, WORD_COUNT};
    fn vault_material() -> vault_store::native_vault::VaultMaterial {
        let mut words = [0; WORD_COUNT];
        words[23] = 102;
        let draft = VaultDraft::restore_for_network(&words, NetworkId::Mainnet).unwrap();

        draft.complete_restore().unwrap()
    }

    fn request() -> vault_protocol::SigningRequest {
        let bytes = match selected_network() {
            NetworkId::Testnet => {
                include_bytes!("../../../fixtures/native-vault/request.cbor").as_slice()
            }
            NetworkId::Mainnet => crate::tests::selected_vault_wires().1.as_slice(),
        };
        let Message::SigningRoundRequest(round) = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::RoundRequest.as_str(),
            bytes,
        )
        .unwrap() else {
            panic!("kind-2 request")
        };
        round.children()[0].request().clone()
    }

    fn schema3_review() -> (SpendReview, ReviewHash) {
        // Other ABI tests switch the process network. Keep the fixture,
        // policy and viewing context on the same selection.
        let _serial = crate::global_c_abi_test_guard();
        let material = vault_material();
        let context = vault_core::signing_account::SigningAccountContext::from_account_export(
            &material.account_export().unwrap(),
        )
        .unwrap();
        let request = request();
        let validated = context
            .validate_member(
                SpendPolicy::provisional(selected_network()),
                &request,
                vault_core::spend::SpendScope::Single,
            )
            .unwrap();
        let review = validated.review().clone();
        assert_eq!(review.schema_version, 3);
        (review, *validated.review_hash())
    }

    fn projection_facts<'a>(
        aggregate: &'a [u8; 32],
        prefix: &'a [u8; 32],
    ) -> RoundReviewProjectionFacts<'a> {
        static OPERATION: [u8; 32] = [0x01; 32];
        static MANIFEST: [u8; 32] = [0x02; 32];
        static MEMBER_CHANGE_INDEX_REVIEWS: [SigningRoundMemberChangeIndexReview; 8] = [
            SigningRoundMemberChangeIndexReview::new(0, false),
            SigningRoundMemberChangeIndexReview::new(1, false),
            SigningRoundMemberChangeIndexReview::new(2, false),
            SigningRoundMemberChangeIndexReview::new(3, false),
            SigningRoundMemberChangeIndexReview::new(4, false),
            SigningRoundMemberChangeIndexReview::new(5, false),
            SigningRoundMemberChangeIndexReview::new(6, false),
            SigningRoundMemberChangeIndexReview::new(7, false),
        ];
        RoundReviewProjectionFacts {
            voting: None,
            operation_id: &OPERATION,
            manifest_digest: &MANIFEST,
            round_index: 0,
            round_count: 1,
            first_ordinal: 0,
            end_ordinal: 1,
            expected_prefix_digest: None,
            projected_prefix_digest: prefix,
            final_round: true,
            review_binding: aggregate,
            fee_zat: 20_000,
            change_index_unusual: false,
            member_change_index_reviews: &MEMBER_CHANGE_INDEX_REVIEWS,
            total_leaving_zat: 30_000,
            projected_response_canonical_bytes: 512,
            projected_response_fragment_count: 2,
            pools: &[],
            verified_intermediates: &[],
        }
    }

    #[test]
    fn round_projection_schema3_preserves_empty_transparent_inputs() {
        let (review, hash) = schema3_review();
        let aggregate = [0x11; 32];
        let prefix = [0x12; 32];
        let bytes = encode_round_review_json(
            projection_facts(&aggregate, &prefix),
            std::iter::once((
                0,
                vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
                hash,
            )),
        )
        .unwrap();
        let value: Value = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(value["schema_version"], 2);
        assert_eq!(value["profile"], "signing_round_v1");
        assert_eq!(
            value["content"]["members"][0]["review"]["schema_version"],
            3
        );
        assert_eq!(
            value["content"]["members"][0]["review"]["transparent_inputs"],
            json!([])
        );
    }

    #[test]
    fn round_terminal_change_fact_is_not_inferred_from_member_candidates() {
        let (mut review, hash) = schema3_review();
        review.change_index_unusual = true;
        let aggregate = [0x11; 32];
        let prefix = [0x12; 32];

        let bytes = encode_round_review_json(
            projection_facts(&aggregate, &prefix),
            std::iter::once((
                0,
                vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
                hash,
            )),
        )
        .unwrap();
        let value: Value = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(
            value["content"]["members"][0]["review"]["change_index_unusual"],
            true
        );
        assert_eq!(
            value["content"]["members"][0]["change_index_unusual"],
            false
        );
        assert_eq!(value["content"]["change_index_unusual"], false);

        review.change_index_unusual = false;
        let mut facts = projection_facts(&aggregate, &prefix);
        facts.change_index_unusual = true;
        let terminal = [SigningRoundMemberChangeIndexReview::new(0, true)];
        facts.member_change_index_reviews = &terminal;
        let bytes = encode_round_review_json(
            facts,
            std::iter::once((
                0,
                vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
                hash,
            )),
        )
        .unwrap();
        let value: Value = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(
            value["content"]["members"][0]["review"]["change_index_unusual"],
            false
        );
        assert_eq!(value["content"]["members"][0]["change_index_unusual"], true);
        assert_eq!(value["content"]["change_index_unusual"], true);
    }

    #[test]
    fn round_projection_schema3_serializes_every_transparent_input_field() {
        let (mut review, hash) = schema3_review();
        review.transparent_inputs.push(ReviewedTransparentInput {
            action_index: 7,
            prevout_txid: [0x21; 32],
            prevout_index: 8,
            value_zat: 9,
            pubkey: [0x02; 33],
            scope: TransparentInputScope::Ephemeral,
            child_index: 10,
            sighash_type: 1,
            sighash: [0x22; 32],
        });
        let aggregate = [0x11; 32];
        let prefix = [0x12; 32];
        let mut facts = projection_facts(&aggregate, &prefix);
        facts.first_ordinal = 4;
        facts.end_ordinal = 5;
        let bytes = encode_round_review_json(
            facts,
            std::iter::once((
                4,
                vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
                hash,
            )),
        )
        .unwrap();
        let value: Value = serde_json::from_slice(&bytes).unwrap();
        let input = &value["content"]["members"][0]["review"]["transparent_inputs"][0];
        assert_eq!(input.as_object().unwrap().len(), 9);
        assert_eq!(input["action_index"], 7);
        assert_eq!(input["prevout_txid"], hex::encode([0x21; 32]));
        assert_eq!(input["prevout_index"], 8);
        assert_eq!(input["value_zat"], 9);
        assert_eq!(input["pubkey"], hex::encode([0x02; 33]));
        assert_eq!(input["scope"], "ephemeral");
        assert_eq!(input["child_index"], 10);
        assert_eq!(input["sighash_type"], 1);
        assert_eq!(input["sighash"], hex::encode([0x22; 32]));
    }

    #[test]
    fn round_projection_schema3_rejects_wrong_schema_and_oversized_member() {
        let (mut review, hash) = schema3_review();
        review.schema_version = 2;
        assert_eq!(
            encode_round_review_json(
                projection_facts(&[0x11; 32], &[0x12; 32]),
                std::iter::once((
                    0,
                    vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
                    hash
                )),
            )
            .unwrap_err(),
            VaultNativeStatus::BindingMismatch
        );
        review.schema_version = 3;
        let mut oversized_address = review.clone();
        oversized_address.outputs[0].address = "x".repeat(vault_core::MAX_REVIEW_ADDRESS_BYTES + 1);
        assert_eq!(
            encode_round_review_json(
                projection_facts(&[0x11; 32], &[0x12; 32]),
                std::iter::once((
                    0,
                    vault_core::signing_round_verification::SigningMemberReview::Payment(
                        &oversized_address,
                    ),
                    hash
                )),
            )
            .unwrap_err(),
            VaultNativeStatus::BindingMismatch
        );

        let member_len = |review: &SpendReview, ordinal, hash: ReviewHash| {
            serde_json::to_vec(&RoundMemberEnvelope {
                global_ordinal: ordinal,
                change_index_unusual: false,
                review: RoundMemberJson::new(review, *hash.as_bytes()),
            })
            .unwrap()
            .len()
        };
        for output in &mut review.outputs {
            output.address = "x".to_owned();
        }
        let padding_output = review.outputs[0].clone();
        while member_len(&review, 0, hash)
            + review.outputs.len() * (vault_core::MAX_REVIEW_ADDRESS_BYTES - 1)
            < MAX_REVIEW_JSON_BYTES
        {
            review.outputs.push(padding_output.clone());
        }
        let mut member_padding = MAX_REVIEW_JSON_BYTES - member_len(&review, 0, hash);
        for output in &mut review.outputs {
            let added = member_padding.min(vault_core::MAX_REVIEW_ADDRESS_BYTES - 1);
            output.address.push_str(&"x".repeat(added));
            member_padding -= added;
        }
        assert_eq!(member_padding, 0);
        assert_eq!(member_len(&review, 0, hash), MAX_REVIEW_JSON_BYTES);
        encode_round_review_json(
            projection_facts(&[0x11; 32], &[0x12; 32]),
            std::iter::once((
                0,
                vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
                hash,
            )),
        )
        .unwrap();

        let expandable_index = review
            .outputs
            .iter()
            .position(|output| output.address.len() < vault_core::MAX_REVIEW_ADDRESS_BYTES)
            .unwrap();
        review.outputs[expandable_index].address.push('x');
        assert_eq!(
            encode_round_review_json(
                projection_facts(&[0x11; 32], &[0x12; 32]),
                std::iter::once((
                    0,
                    vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
                    hash
                )),
            )
            .unwrap_err(),
            VaultNativeStatus::ResponseLimit
        );

        review.outputs[expandable_index].address.pop();
        let first = review.clone();
        let mut second = review;
        let aggregate = [0x11; 32];
        let prefix = [0x12; 32];
        let mut two_member_facts = projection_facts(&aggregate, &prefix);
        two_member_facts.end_ordinal = 2;
        let oversized_wrapper = encode_round_review_json_with_cap(
            two_member_facts,
            [(0, &first, hash), (1, &second, hash)]
                .into_iter()
                .map(|(ordinal, review, hash)| {
                    (
                        ordinal,
                        vault_core::signing_round_verification::SigningMemberReview::Payment(
                            review,
                        ),
                        hash,
                    )
                }),
            MAX_OUTPUT_BYTES + 4096,
        )
        .unwrap();
        let wrapper_overage = oversized_wrapper.len() - MAX_OUTPUT_BYTES;
        assert!(wrapper_overage > 0);
        let mut wrapper_padding = wrapper_overage;
        for output in &mut second.outputs {
            let removed = wrapper_padding.min(output.address.len() - 1);
            output.address.truncate(output.address.len() - removed);
            wrapper_padding -= removed;
        }
        assert_eq!(wrapper_padding, 0);

        let mut two_member_facts = projection_facts(&aggregate, &prefix);
        two_member_facts.end_ordinal = 2;
        let exact_wrapper = encode_round_review_json_with_cap(
            two_member_facts,
            [(0, &first, hash), (1, &second, hash)]
                .into_iter()
                .map(|(ordinal, review, hash)| {
                    (
                        ordinal,
                        vault_core::signing_round_verification::SigningMemberReview::Payment(
                            review,
                        ),
                        hash,
                    )
                }),
            MAX_OUTPUT_BYTES,
        )
        .unwrap();
        assert_eq!(exact_wrapper.len(), MAX_OUTPUT_BYTES);

        second.outputs[0].address.push('x');
        let mut two_member_facts = projection_facts(&aggregate, &prefix);
        two_member_facts.end_ordinal = 2;
        assert_eq!(
            encode_round_review_json_with_cap(
                two_member_facts,
                [(0, &first, hash), (1, &second, hash)].into_iter().map(
                    |(ordinal, review, hash)| (
                        ordinal,
                        vault_core::signing_round_verification::SigningMemberReview::Payment(
                            review
                        ),
                        hash
                    )
                ),
                MAX_OUTPUT_BYTES,
            )
            .unwrap_err(),
            VaultNativeStatus::ResponseLimit
        );
    }

    #[test]
    fn round_projection_strict_validator_rejects_key_hex_scope_and_ordinal_mutations() {
        let (mut review, hash) = schema3_review();
        review.transparent_inputs.push(ReviewedTransparentInput {
            action_index: 0,
            prevout_txid: [0x31; 32],
            prevout_index: 1,
            value_zat: 2,
            pubkey: [0x02; 33],
            scope: TransparentInputScope::External,
            child_index: 3,
            sighash_type: 1,
            sighash: [0x32; 32],
        });
        let aggregate = [0x41; 32];
        let prefix = [0x42; 32];
        let mut facts = projection_facts(&aggregate, &prefix);
        facts.first_ordinal = 7;
        facts.end_ordinal = 8;
        let mut encode_facts = projection_facts(&aggregate, &prefix);
        encode_facts.first_ordinal = 7;
        encode_facts.end_ordinal = 8;
        let bytes = encode_round_review_json(
            encode_facts,
            std::iter::once((
                7,
                vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
                hash,
            )),
        )
        .unwrap();
        let expected = [RoundMemberEnvelope {
            global_ordinal: 7,
            change_index_unusual: false,
            review: RoundMemberJson::new(&review, *hash.as_bytes()),
        }];
        for mutate in [
            |value: &mut Value| {
                value["content"]
                    .as_object_mut()
                    .unwrap()
                    .remove("fee_above_standard");
            },
            |value: &mut Value| {
                value["content"]
                    .as_object_mut()
                    .unwrap()
                    .remove("change_index_unusual");
            },
            |value: &mut Value| {
                value["content"]["fee_above_standard"] = json!(true);
            },
            |value: &mut Value| {
                value["content"]["members"][0]["review"]["fee_above_standard"] = json!(true);
            },
            |value: &mut Value| {
                value["content"]["members"][0]["review"]
                    .as_object_mut()
                    .unwrap()
                    .remove("fee_above_standard");
            },
            |value: &mut Value| {
                value["content"]["members"][0]["review"]
                    .as_object_mut()
                    .unwrap()
                    .remove("change_index_unusual");
            },
            |value: &mut Value| {
                value["content"]["members"][0]["review"]
                    .as_object_mut()
                    .unwrap()
                    .remove("opaque_zero_outputs");
            },
            |value: &mut Value| {
                value["content"]["members"][0]
                    .as_object_mut()
                    .unwrap()
                    .remove("change_index_unusual");
            },
            |value: &mut Value| {
                value["content"]["members"][0]["review"]["inputs"][0]
                    .as_object_mut()
                    .unwrap()
                    .remove("address_source");
            },
            |value: &mut Value| {
                value["content"]["members"][0]["review"]["inputs"][0]["address_source"] =
                    json!("one_time");
            },
            |value: &mut Value| {
                value["content"]["members"][0]["review"]["inputs"][0]["address_source"] = json!(21);
            },
            |value: &mut Value| value["content"]["members"][0]["global_ordinal"] = json!(8),
            |value: &mut Value| {
                value["content"]["members"][0]["review"]["review_hash"] = json!("0")
            },
            |value: &mut Value| value["operation_id"] = json!(hex::encode([0x99; 32])),
            |value: &mut Value| value["review_binding"] = json!(hex::encode([0x98; 32])),
            |value: &mut Value| value["content"]["fee_zat"] = json!("20000"),
            |value: &mut Value| {
                value["content"]["members"].as_array_mut().unwrap().clear();
            },
            |value: &mut Value| {
                value["content"]["members"][0]["review"]["transparent_inputs"][0]["scope"] =
                    json!("change")
            },
            |value: &mut Value| {
                value["content"]["members"][0]["review"]["transparent_inputs"][0]
                    .as_object_mut()
                    .unwrap()
                    .insert("unknown".to_owned(), json!(true));
            },
            |value: &mut Value| {
                value["content"]["members"][0]["review"]["outputs"][0]["address"] =
                    json!("x".repeat(vault_core::MAX_REVIEW_ADDRESS_BYTES + 1));
            },
            |value: &mut Value| {
                value["content"]["members"][0]["review"]["outputs"][0]["address"] =
                    json!("not printable\n");
            },
        ] {
            let mut value: Value = serde_json::from_slice(&bytes).unwrap();
            mutate(&mut value);
            let mutated = serde_json::to_vec(&value).unwrap();
            assert_eq!(
                strict_round_review_json(&mutated, &expected, &facts),
                Err(VaultNativeStatus::BindingMismatch)
            );
        }
    }

    #[test]
    fn round_projection_strict_validator_binds_each_opaque_count_pool_and_presence() {
        let (mut review, hash) = schema3_review();
        // A controlled projection source isolates JSON equality from transaction
        // admission. These constructed facts are not evidence that a PCZT meets
        // the private, same-Action counterpart predicate.
        let input = review
            .inputs
            .iter()
            .find(|input| {
                input.authorization == InputAuthorization::Required && input.value_zat > 0
            })
            .unwrap()
            .clone();
        for index in 0..2 {
            let mut orchard_input = input.clone();
            orchard_input.pool = ReviewPool::Orchard;
            orchard_input.action_index = index;
            orchard_input.nullifier = [0x71 + index as u8; 32];
            review.inputs.push(orchard_input);
        }
        review.opaque_zero_outputs = vec![OpaqueZeroOutputCount {
            pool: ReviewPool::Orchard,
            count: 2,
        }];
        let positive_required_orchard_inputs = review
            .inputs
            .iter()
            .filter(|input| {
                input.pool == ReviewPool::Orchard
                    && input.authorization == InputAuthorization::Required
                    && input.value_zat > 0
            })
            .count();
        assert_eq!(positive_required_orchard_inputs, 2);

        let aggregate = [0x71; 32];
        let prefix = [0x72; 32];
        let bytes = encode_round_review_json(
            projection_facts(&aggregate, &prefix),
            std::iter::once((
                0,
                vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
                hash,
            )),
        )
        .unwrap();
        let facts = projection_facts(&aggregate, &prefix);
        let expected = [RoundMemberEnvelope {
            global_ordinal: 0,
            change_index_unusual: false,
            review: RoundMemberJson::new(&review, *hash.as_bytes()),
        }];
        assert_eq!(strict_round_review_json(&bytes, &expected, &facts), Ok(()));

        // Both 2 and 1 fit the positive-input consistency ceiling. The native
        // generation boundary must compare the exact count, including an
        // undercount, rather than treating that ceiling as authority.
        assert!(1 < positive_required_orchard_inputs);
        for (case, mutate) in [
            (
                "in-bound undercount",
                (|value: &mut Value| {
                    value["opaque_zero_outputs"][0]["count"] = json!(1);
                }) as fn(&mut Value),
            ),
            ("overcount", |value: &mut Value| {
                value["opaque_zero_outputs"][0]["count"] = json!(3);
            }),
            ("wrong pool", |value: &mut Value| {
                value["opaque_zero_outputs"][0]["pool"] = json!("ironwood");
            }),
            ("missing field", |value: &mut Value| {
                value.as_object_mut().unwrap().remove("opaque_zero_outputs");
            }),
            ("missing entry", |value: &mut Value| {
                value["opaque_zero_outputs"] = json!([]);
            }),
            ("extra entry", |value: &mut Value| {
                value["opaque_zero_outputs"] = json!([
                    {"pool": "orchard", "count": 2},
                    {"pool": "ironwood", "count": 1}
                ]);
            }),
        ] {
            let mut value: Value = serde_json::from_slice(&bytes).unwrap();
            mutate(&mut value["content"]["members"][0]["review"]);
            let mutated = serde_json::to_vec(&value).unwrap();
            // Exercise generation-time comparison directly. approve() accepts
            // no caller-edited review JSON and is not invoked by this test.
            assert_eq!(
                strict_round_review_json(&mutated, &expected, &facts),
                Err(VaultNativeStatus::BindingMismatch),
                "{case}"
            );
        }
    }

    #[test]
    fn round_projection_capped_writer_rejects_plus_one_without_partial_write() {
        let mut bytes = Vec::new();
        bytes.try_reserve_exact(4).unwrap();
        let mut writer = CappedReviewWriter {
            bytes: &mut bytes,
            cap: 4,
        };
        assert_eq!(writer.write(&[1, 2, 3, 4]).unwrap(), 4);
        assert!(writer.write(&[5]).is_err());
        assert_eq!(writer.bytes.as_slice(), &[1, 2, 3, 4]);

        let mut counter = CountingWriter {
            len: usize::MAX,
            cap: usize::MAX,
        };
        assert!(counter.write(&[1]).is_err());

        let mut reserve = Vec::<u8>::new();
        assert!(reserve.try_reserve_exact(usize::MAX).is_err());

        let (review, hash) = schema3_review();
        let aggregate = [0x61; 32];
        let prefix = [0x62; 32];
        let exact = encode_round_review_json_with_cap(
            projection_facts(&aggregate, &prefix),
            std::iter::once((
                0,
                vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
                hash,
            )),
            MAX_OUTPUT_BYTES,
        )
        .unwrap();
        assert_eq!(
            encode_round_review_json_with_cap(
                projection_facts(&aggregate, &prefix),
                std::iter::once((
                    0,
                    vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
                    hash
                )),
                exact.len(),
            )
            .unwrap()
            .as_slice(),
            exact.as_slice()
        );
        assert_eq!(
            encode_round_review_json_with_cap(
                projection_facts(&aggregate, &prefix),
                std::iter::once((
                    0,
                    vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
                    hash
                )),
                exact.len() - 1,
            )
            .unwrap_err(),
            VaultNativeStatus::ResponseLimit
        );
    }
}
