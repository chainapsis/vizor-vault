//! Signing-round review projection without flat request ownership.

use super::*;
use serde::{Deserialize, Serialize, Serializer, ser::SerializeSeq};
#[cfg(test)]
use serde_json::{Value, json};
use std::io::{self, Write};
#[cfg(test)]
use vizor_vault_core::spend::SpendPolicy;
use vizor_vault_core::{
    signing_round_verification::SigningRoundMemberChangeIndexReview,
    signing_round_verification::SigningRoundPoolReview,
    signing_round_verification::SigningRoundVerifiedIntermediate, spend::ActionCount,
    spend::AddressKind, spend::InputAuthorization, spend::OpaqueZeroOutputCount, spend::OutputRole,
    spend::PoolBalance, spend::ReceiverKind, spend::ReviewPool, spend::SignatureLocation,
    spend::SpendMemoKind, spend::SpendReview, spend::SpendScope,
    transparent_inputs::ReviewedTransparentInput, transparent_inputs::TransparentInputScope,
};

mod presentation;
use presentation::{MemberAmounts, Presentation, member_amounts, presentation};

const SIGNING_REVIEW_SCHEMA_VERSION: u8 = 1;

// These are review envelope purposes. PQ input/output kinds are separate.
pub(crate) const PAYMENT_PURPOSE: &str = "payment";
const KEY_SWITCH_PURPOSE: &str = "key_switch";
const PQ_SHIELDED_PURPOSE: &str = "pq_shielded";
pub(crate) const VOTING_PURPOSE: &str = "voting_delegation";

const MAX_REVIEW_JSON_BYTES: usize = vizor_vault_protocol::signing_limits::MEMBER_JSON_BYTES;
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
        ReviewPool::QuantumSafe => "quantum_safe",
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
        OutputRole::ClaimedOwnPayment => "claimed_own_payment",
    }
}

fn address_kind(value: AddressKind) -> &'static str {
    match value {
        AddressKind::Unified => "unified",
        AddressKind::Sapling => "sapling",
        AddressKind::Transparent => "transparent",
        AddressKind::Tex => "tex",
        AddressKind::QuantumSafe => "quantum_safe",
    }
}

fn receiver_kind(value: ReceiverKind) -> &'static str {
    match value {
        ReceiverKind::Transparent => "transparent",
        ReceiverKind::Sapling => "sapling",
        ReceiverKind::Orchard => "orchard",
        ReceiverKind::QuantumSafe => "quantum_safe",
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
        && value.len() <= vizor_vault_core::MAX_REVIEW_ADDRESS_BYTES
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
    QuantumSafe,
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
    ClaimedOwnPayment,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
enum JsonAddressKind {
    Unified,
    Sapling,
    Transparent,
    Tex,
    QuantumSafe,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
enum JsonReceiverKind {
    Transparent,
    Sapling,
    Orchard,
    QuantumSafe,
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
        JsonPool::QuantumSafe => "quantum_safe",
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
        JsonOutputRole::ClaimedOwnPayment => "claimed_own_payment",
    }
}

fn json_address_kind_name(value: JsonAddressKind) -> &'static str {
    match value {
        JsonAddressKind::Unified => "unified",
        JsonAddressKind::Sapling => "sapling",
        JsonAddressKind::Transparent => "transparent",
        JsonAddressKind::Tex => "tex",
        JsonAddressKind::QuantumSafe => "quantum_safe",
    }
}

fn json_receiver_kind_name(value: JsonReceiverKind) -> &'static str {
    match value {
        JsonReceiverKind::Transparent => "transparent",
        JsonReceiverKind::Sapling => "sapling",
        JsonReceiverKind::Orchard => "orchard",
        JsonReceiverKind::QuantumSafe => "quantum_safe",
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

// Serde's derived struct decoder also accepts positional arrays. These closed
// JSON records require an object at every boundary. Feed the unchanged derived
// field decoder only MapAccess, preserving duplicate/missing/unknown checks and
// each field's existing ownership and erasure on partial failure. No Value tree
// or additional private-string copy is introduced.
macro_rules! closed_json_object {
    (struct $name:ident $(<$content:ident>)? {
        $( $(#[$attribute:meta])* $field:ident: $ty:ty, )*
    }) => {
        struct $name $(<$content>)? {
            $( $field: $ty, )*
        }

        impl<'de $(, $content: Deserialize<'de>)?> Deserialize<'de> for $name $(<$content>)? {
            fn deserialize<D: serde::Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
                struct ObjectVisitor $(<$content>)? (std::marker::PhantomData<$name $(<$content>)?>);

                impl<'de $(, $content: Deserialize<'de>)?> serde::de::Visitor<'de>
                    for ObjectVisitor $(<$content>)?
                {
                    type Value = $name $(<$content>)?;

                    fn expecting(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                        formatter.write_str("a JSON object")
                    }

                    fn visit_map<A: serde::de::MapAccess<'de>>(self, map: A) -> Result<Self::Value, A::Error> {
                        #[derive(Deserialize)]
                        #[serde(deny_unknown_fields)]
                        struct Fields $(<$content>)? {
                            $( $(#[$attribute])* $field: $ty, )*
                        }
                        let fields: Fields $(<$content>)? = Deserialize::deserialize(
                            serde::de::value::MapAccessDeserializer::new(map)
                        )?;
                        Ok($name { $( $field: fields.$field, )* })
                    }
                }

                deserializer.deserialize_map(ObjectVisitor(std::marker::PhantomData))
            }
        }
    };
}

closed_json_object! {
struct JsonScope {
    kind: JsonScopeKind,
}
}

closed_json_object! {
struct JsonInput {
    pool: JsonPool,
    action_index: u32,
    value_zat: u64,
    nullifier: String,
    randomized_key: String,
    authorization: JsonAuthorization,
    address_source: vizor_vault_core::spend::AddressSource,
}
}

closed_json_object! {
struct JsonOutput {
    pool: JsonPool,
    action_index: u32,
    role: JsonOutputRole,
    address_kind: JsonAddressKind,
    receiver_kind: JsonReceiverKind,
    address: String,
    receiver_hex: String,
    amount_zat: u64,
    #[serde(deserialize_with = "required_nullable")]
    memo_hex: Option<String>,
    memo_kind: JsonMemoKind,
}
}

closed_json_object! {
struct JsonOpaqueZeroOutputCount {
    pool: JsonPool,
    count: u32,
}
}

closed_json_object! {
struct JsonPoolBalance {
    pool: JsonPool,
    input_zat: u64,
    output_zat: u64,
    net_zat: i128,
}
}

closed_json_object! {
struct JsonSignature {
    pool: JsonPool,
    action_index: u32,
}
}

closed_json_object! {
struct JsonActionCount {
    pool: JsonPool,
    actions: u32,
}
}

closed_json_object! {
struct JsonResourceUsage {
    signer_pczt_bytes: u32,
    total_actions: u32,
    required_signatures: u32,
    review_protobuf_bytes: u32,
}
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

struct RoundInputs<'a>(&'a [vizor_vault_core::spend::SpendInput]);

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
struct RoundCoinInput<'a> {
    receiver_kind: &'static str,
    action_index: u32,
    prevout_txid: HexBytes<'a>,
    prevout_index: u32,
    value_zat: u64,
    commitment: HexBytes<'a>,
    key_index: u32,
    digest: HexBytes<'a>,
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

struct RoundOutputs<'a>(&'a [vizor_vault_core::spend::SpendOutput]);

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
    review_protobuf_bytes: u32,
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
    quantum_safe_inputs: Vec<RoundCoinInput<'a>>,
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
                vizor_vault_core::ReviewNetwork::Mainnet => "mainnet",
                vizor_vault_core::ReviewNetwork::Testnet => "testnet",
            },
            account_commitment: HexBytes(&review.account_commitment),
            transaction_version: review.transaction_version,
            consensus_branch_id: review.consensus_branch_id,
            expiry_height: review.expiry_height,
            scope: RoundScopeJson { kind: "single" },
            effect_hash: HexBytes(&review.effect_hash),
            shielded_sighash: HexBytes(&review.shielded_sighash),
            inputs: RoundInputs(&review.inputs),
            quantum_safe_inputs: review
                .quantum_safe_inputs
                .iter()
                .map(|row| RoundCoinInput {
                    receiver_kind: receiver_kind(row.receiver_kind),
                    action_index: row.action_index,
                    prevout_txid: HexBytes(&row.prevout_txid),
                    prevout_index: row.prevout_index,
                    value_zat: row.value_zat,
                    commitment: HexBytes(&row.commitment),
                    key_index: row.key_index,
                    digest: HexBytes(&row.digest),
                })
                .collect(),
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
                review_protobuf_bytes: review.resource_usage.review_protobuf_bytes,
            },
        }
    }
}

#[derive(Serialize)]
struct RoundMemberEnvelope<'a> {
    ordinal: u32,
    change_index_unusual: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    coin_funding: Option<presentation::CoinFunding>,
    amounts: MemberAmounts,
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
                    vizor_vault_protocol::PoolId::Transparent => "transparent",
                    vizor_vault_protocol::PoolId::Sapling => "sapling",
                    vizor_vault_protocol::PoolId::Orchard => "orchard",
                    vizor_vault_protocol::PoolId::Ironwood => "ironwood",
                    vizor_vault_protocol::PoolId::QuantumSafe => "quantum_safe",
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
                    vizor_vault_protocol::PoolId::Transparent => "transparent",
                    vizor_vault_protocol::PoolId::Sapling => "sapling",
                    vizor_vault_protocol::PoolId::Orchard => "orchard",
                    vizor_vault_protocol::PoolId::Ironwood => "ironwood",
                    vizor_vault_protocol::PoolId::QuantumSafe => "quantum_safe",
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

fn network_name(network: vizor_vault_protocol::NetworkId) -> &'static str {
    match network {
        vizor_vault_protocol::NetworkId::Mainnet => "mainnet",
        vizor_vault_protocol::NetworkId::Testnet => "testnet",
    }
}

#[derive(Serialize)]
struct RoundReviewJson<'a, C: Serialize> {
    schema_version: u8,
    profile: &'static str,
    purpose: &'static str,
    operation_id: HexBytes<'a>,
    request_digest: HexBytes<'a>,
    network: &'static str,
    account_commitment: HexBytes<'a>,
    member_count: u32,
    review_binding: HexBytes<'a>,
    projected_response_geometry: RoundResponseGeometryJson,
    content: C,
}

#[derive(Serialize)]
struct RoundPaymentContent<'a> {
    presentation: Presentation,
    fee_zat: u64,
    fee_above_standard: bool,
    change_index_unusual: bool,
    total_leaving_zat: u64,
    pools: RoundAggregatePools<'a>,
    verified_intermediates: RoundIntermediates<'a>,
    members: &'a [RoundMemberEnvelope<'a>],
}

pub(super) struct RoundReviewProjectionFacts<'a> {
    pub voting: Option<&'a vizor_vault_core::signing_round_verification::SigningRoundVotingReview>,
    pub operation_id: &'a [u8; 32],
    pub request_digest: &'a [u8; 32],
    pub network: vizor_vault_protocol::NetworkId,
    pub account_commitment: &'a [u8; 32],
    pub member_count: u32,
    pub review_binding: &'a [u8; 32],
    pub fee_zat: u64,
    pub fee_above_standard: bool,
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
    if review.schema_version != vizor_vault_core::spend::SPEND_REVIEW_SCHEMA_VERSION
        || !matches!(review.scope, SpendScope::Single)
    {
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
        .and_then(|value| value.checked_add(review.quantum_safe_inputs.len()))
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
            vizor_vault_core::signing_round_verification::SigningMemberReview<'a>,
            vizor_vault_protocol::ReviewHash,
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
            vizor_vault_core::signing_round_verification::SigningMemberReview<'a>,
            vizor_vault_protocol::ReviewHash,
        ),
    >,
    output_cap: usize,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    if facts.voting.is_some() {
        return encode_voting_round_review_json(facts, members, output_cap);
    }
    let member_count = members.len();
    if member_count == 0
        || member_count > vizor_vault_protocol::MAX_SIGNING_ROUND_MEMBERS
        || member_count != facts.member_count as usize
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
        let vizor_vault_core::signing_round_verification::SigningMemberReview::Payment(review) =
            review
        else {
            return Err(VaultNativeStatus::BindingMismatch);
        };
        round_projection_preflight(review)?;
        let mut terminal_facts = facts
            .member_change_index_reviews
            .iter()
            .filter(|fact| fact.ordinal() == ordinal);
        let terminal_fact = terminal_facts
            .next()
            .ok_or(VaultNativeStatus::BindingMismatch)?;
        if terminal_facts.next().is_some() {
            return Err(VaultNativeStatus::BindingMismatch);
        }
        let member = RoundMemberEnvelope {
            ordinal,
            change_index_unusual: terminal_fact.unusual(),
            coin_funding: presentation::member_coin_funding(review),
            amounts: member_amounts(review)?,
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
        schema_version: SIGNING_REVIEW_SCHEMA_VERSION,
        profile: "signing_request",
        purpose: PAYMENT_PURPOSE,
        operation_id: HexBytes(facts.operation_id),
        request_digest: HexBytes(facts.request_digest),
        network: network_name(facts.network),
        account_commitment: HexBytes(facts.account_commitment),
        member_count: facts.member_count,
        review_binding: HexBytes(facts.review_binding),
        projected_response_geometry: RoundResponseGeometryJson {
            canonical_bytes: facts.projected_response_canonical_bytes,
            fragment_count: facts.projected_response_fragment_count,
            max_qr_side: None,
            qr_payload_bytes: None,
        },
        content: RoundPaymentContent {
            presentation: presentation(&projected, facts.verified_intermediates, facts.pools)?,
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

closed_json_object! {
struct StrictCoinInput {
    receiver_kind: JsonReceiverKind,
    action_index: u32,
    prevout_txid: String,
    prevout_index: u32,
    value_zat: u64,
    commitment: String,
    key_index: u32,
    digest: String,
}
}

closed_json_object! {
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
}

closed_json_object! {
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
    quantum_safe_inputs: Vec<StrictCoinInput>,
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
}

closed_json_object! {
struct StrictMemberAmounts {
    destination_zat: u64,
    change_zat: u64,
    unlisted_change_zat: u64,
}
}

impl StrictMemberAmounts {
    fn matches(&self, expected: &MemberAmounts) -> bool {
        self.destination_zat == expected.destination_zat
            && self.change_zat == expected.change_zat
            && self.unlisted_change_zat == expected.unlisted_change_zat
    }
}

closed_json_object! {
struct StrictRoundMemberEnvelope {
    ordinal: u32,
    change_index_unusual: bool,
    #[serde(default, deserialize_with = "present_coin_field")]
    coin_funding: Option<presentation::CoinFunding>,
    amounts: StrictMemberAmounts,
    review: StrictRoundMember,
}
}

closed_json_object! {
struct StrictRoundGeometry {
    canonical_bytes: usize,
    fragment_count: usize,
    #[serde(deserialize_with = "required_nullable")]
    max_qr_side: Option<usize>,
    #[serde(deserialize_with = "required_nullable")]
    qr_payload_bytes: Option<usize>,
}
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

closed_json_object! {
struct StrictRoundPool {
    pool: JsonPool,
    input_zat: u64,
    owned_output_zat: u64,
    external_output_zat: u64,
    net_zat: String,
}
}

closed_json_object! {
struct StrictRoundIntermediate {
    parent_ordinal: u32,
    pool: JsonPool,
    action_index: u32,
    value_zat: u64,
}
}

closed_json_object! {
struct StrictRoundEnvelope<Content> {
    schema_version: u8,
    profile: String,
    purpose: String,
    operation_id: String,
    request_digest: String,
    network: JsonNetwork,
    account_commitment: String,
    member_count: u32,
    review_binding: String,
    projected_response_geometry: StrictRoundGeometry,
    content: Content,
}
}

fn present_coin_field<'de, D: serde::Deserializer<'de>, T: Deserialize<'de>>(
    d: D,
) -> Result<Option<T>, D::Error> {
    T::deserialize(d).map(Some)
}

closed_json_object! {
struct StrictPresentation {
    action: presentation::Action,
    #[serde(default, deserialize_with = "present_coin_field")]
    coin_funding: Option<presentation::CoinFunding>,
    #[serde(default, deserialize_with = "present_coin_field")]
    coin_warning: Option<presentation::CoinWarning>,
    #[serde(default, deserialize_with = "present_coin_field")]
    public_recipient_count: Option<usize>,
    headline_zat: u64,
    recipient_count: usize,
    external_outgoing_zat: u64,
    unlisted_change_zat: u64,
    #[serde(default, deserialize_with = "present_coin_field")]
    vault_funds_zat: Option<u64>,
}
}

closed_json_object! {
struct StrictPaymentContent {
    presentation: StrictPresentation,
    fee_zat: u64,
    fee_above_standard: bool,
    change_index_unusual: bool,
    total_leaving_zat: u64,
    pools: Vec<StrictRoundPool>,
    verified_intermediates: Vec<StrictRoundIntermediate>,
    members: Vec<StrictRoundMemberEnvelope>,
}
}

fn decode_round_envelope<Content: serde::de::DeserializeOwned>(
    bytes: &[u8],
    facts: &RoundReviewProjectionFacts<'_>,
    purpose: &str,
) -> Result<StrictRoundEnvelope<Content>, VaultNativeStatus> {
    let value: StrictRoundEnvelope<Content> =
        serde_json::from_slice(bytes).map_err(|_| VaultNativeStatus::BindingMismatch)?;
    let network = match facts.network {
        vizor_vault_protocol::NetworkId::Mainnet => JsonNetwork::Mainnet,
        vizor_vault_protocol::NetworkId::Testnet => JsonNetwork::Testnet,
    };
    if value.schema_version != SIGNING_REVIEW_SCHEMA_VERSION
        || value.profile != "signing_request"
        || value.purpose != purpose
        || value.operation_id != hex::encode(facts.operation_id)
        || value.request_digest != hex::encode(facts.request_digest)
        || value.network != network
        || value.account_commitment != hex::encode(facts.account_commitment)
        || value.member_count != facts.member_count
        || !(1..=vizor_vault_protocol::MAX_SIGNING_ROUND_MEMBERS as u32)
            .contains(&value.member_count)
        || value.review_binding != hex::encode(facts.review_binding)
        || !is_lower_hex(&value.operation_id, Some(32))
        || !is_lower_hex(&value.request_digest, Some(32))
        || !is_lower_hex(&value.account_commitment, Some(32))
        || !is_lower_hex(&value.review_binding, Some(32))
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
    Ok(value)
}

mod hwks;
#[cfg(test)]
pub(crate) mod review_codes;
pub(super) use hwks::encode_hwks_review;
mod voting;
use voting::encode_voting_round_review_json;

fn strict_round_review_json(
    bytes: &[u8],
    expected_members: &[RoundMemberEnvelope<'_>],
    facts: &RoundReviewProjectionFacts<'_>,
) -> Result<(), VaultNativeStatus> {
    let value = decode_round_envelope::<StrictPaymentContent>(bytes, facts, "payment")?;
    let content = value.content;
    let expected_presentation =
        presentation(expected_members, facts.verified_intermediates, facts.pools)?;
    if content.presentation.action != expected_presentation.action
        || content.presentation.coin_funding != expected_presentation.coin_funding
        || content.presentation.coin_warning != expected_presentation.coin_warning
        || content.presentation.public_recipient_count
            != expected_presentation.public_recipient_count
        || content.presentation.headline_zat != expected_presentation.headline_zat
        || content.presentation.recipient_count != expected_presentation.recipient_count
        || content.presentation.external_outgoing_zat != expected_presentation.external_outgoing_zat
        || content.presentation.unlisted_change_zat != expected_presentation.unlisted_change_zat
        || content.presentation.vault_funds_zat != expected_presentation.vault_funds_zat
        || content.members.len() != expected_members.len()
        || content.members.len() != value.member_count as usize
        || content.pools.len() != facts.pools.len()
        || content.verified_intermediates.len() != facts.verified_intermediates.len()
        || content.fee_zat != facts.fee_zat
        || content.fee_above_standard != facts.fee_above_standard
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
            vizor_vault_protocol::PoolId::Transparent => JsonPool::Transparent,
            vizor_vault_protocol::PoolId::Sapling => JsonPool::Sapling,
            vizor_vault_protocol::PoolId::Orchard => JsonPool::Orchard,
            vizor_vault_protocol::PoolId::Ironwood => JsonPool::Ironwood,
            vizor_vault_protocol::PoolId::QuantumSafe => JsonPool::QuantumSafe,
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
            vizor_vault_protocol::PoolId::Transparent => JsonPool::Transparent,
            vizor_vault_protocol::PoolId::Sapling => JsonPool::Sapling,
            vizor_vault_protocol::PoolId::Orchard => JsonPool::Orchard,
            vizor_vault_protocol::PoolId::Ironwood => JsonPool::Ironwood,
            vizor_vault_protocol::PoolId::QuantumSafe => JsonPool::QuantumSafe,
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
        let expected_ordinal = expected_projection.ordinal;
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
                            ReviewPool::QuantumSafe => JsonPool::QuantumSafe,
                        }
                        && actual.count == expected.count
                });
        if envelope.ordinal != expected_ordinal
            || envelope.change_index_unusual != expected_projection.change_index_unusual
            || envelope.coin_funding != presentation::member_coin_funding(expected)
            || !envelope.amounts.matches(&member_amounts(expected)?)
            || !envelope.amounts.matches(&expected_projection.amounts)
            || u32::try_from(index).ok() != Some(envelope.ordinal)
            || member.schema_version != vizor_vault_core::spend::SPEND_REVIEW_SCHEMA_VERSION
            || member.network
                != match expected.network {
                    vizor_vault_core::ReviewNetwork::Mainnet => JsonNetwork::Mainnet,
                    vizor_vault_core::ReviewNetwork::Testnet => JsonNetwork::Testnet,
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
            || member.quantum_safe_inputs.len() != expected.quantum_safe_inputs.len()
            || member
                .quantum_safe_inputs
                .iter()
                .zip(&expected.quantum_safe_inputs)
                .any(|(row, input)| {
                    json_receiver_kind_name(row.receiver_kind) != receiver_kind(input.receiver_kind)
                        || row.action_index != input.action_index
                        || row.prevout_txid != hex::encode(input.prevout_txid)
                        || row.prevout_index != input.prevout_index
                        || row.value_zat != input.value_zat
                        || row.commitment != hex::encode(input.commitment)
                        || row.key_index != input.key_index
                        || row.digest != hex::encode(input.digest)
                })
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
            || member.resource_usage.review_protobuf_bytes
                != expected.resource_usage.review_protobuf_bytes
            || !matches!(member.scope.kind, JsonScopeKind::Single)
            || !matches!(member.transaction_version, 5..=7)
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
            || member.resource_usage.review_protobuf_bytes == 0
            || member.inputs.iter().any(|input| {
                !is_lower_hex(&input.nullifier, Some(32))
                    || !is_lower_hex(&input.randomized_key, Some(32))
                    || (input.address_source != vizor_vault_core::spend::AddressSource::Standard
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
mod tests;
