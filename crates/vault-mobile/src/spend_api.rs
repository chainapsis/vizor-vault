//! Native-only schema-2 shared-spend admission and signing adapter.

use super::*;
use serde::{Serialize, Serializer, ser::SerializeSeq};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::io::{self, Write};
use vault_core::{
    native_operation::{
        BeginError, NativeSpendOperation, SigningRoundMemberChangeIndexReview,
        SigningRoundPoolReview, SigningRoundVerifiedIntermediate, SpendReviewBinding,
    },
    spend_v2::{
        ActionCountV2, AddressKindV2, InputAuthorizationV2, OpaqueZeroOutputCountV2, OutputRoleV2,
        PoolBalanceV2, PreflightedSpendV2, ReceiverKindV2, ReviewPoolV2, SignatureLocationV2,
        SpendMemoKindV2, SpendPolicyV2, SpendReviewV2, SpendScopeV2, ValidatedSpendV2,
        preflight_spend_v2,
    },
    transparent_inputs::{ReviewedTransparentInput, TransparentInputScope},
};

const SCAN_TIMEOUT: Duration = Duration::from_secs(120);
pub(super) const REVIEW_TIMEOUT: Duration = Duration::from_secs(300);
pub(super) const AUTH_TIMEOUT: Duration = Duration::from_secs(120);
const RESPONSE_TIMEOUT: Duration = Duration::from_secs(120);
const MAX_REVIEW_JSON_BYTES: usize = 128 * 1024;
const MAX_SPEND_RESPONSE_DISPLAY_INPUT: usize = vault_protocol::MAX_ENVELOPE_BYTES;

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

pub(super) struct SpendScanningSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) opened_at: Instant,
    pub(super) lifetime: qr_lifetime::QrLifetime,
    reassembler: UrReassembler,
}

pub(super) struct SpendPreflightSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) opened_at: Instant,
    pub(super) lifetime: qr_lifetime::QrLifetime,
    pub(super) request: SpendPreflightRequest,
}

pub(super) enum SpendPreflightRequest {
    Legacy(PreflightedSpendV2),
    IndependentBatch(vault_protocol::IndependentBatchRequest),
}

pub(super) struct SpendClaimSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) lifetime: qr_lifetime::QrLifetime,
    pub(super) action_deadline: Instant,
    pub(super) profile: u32,
}

pub(super) struct SpendReviewSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) lifetime: qr_lifetime::QrLifetime,
    pub(super) viewing_generation: u64,
    request: ValidatedSpendV2,
    policy: crate::one_time_policy::Claim,
}

pub(super) struct SpendSigningSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) lifetime: qr_lifetime::QrLifetime,
    pub(super) action_deadline: Instant,
    lease: Zeroizing<[u8; HANDLE_BYTES]>,
    binding: Zeroizing<VaultSpendBinding>,
    required: Vec<SignatureLocationV2>,
}

pub(super) struct SpendAuthorizingSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) lifetime: qr_lifetime::QrLifetime,
    pub(super) action_deadline: Instant,
    pub(super) viewing_generation: u64,
    operation: NativeSpendOperation,
    policy: crate::one_time_policy::Claim,
    binding: Zeroizing<VaultSpendBinding>,
    required: Vec<SignatureLocationV2>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum SpendRenderStage {
    Ready,
    Rendering,
    Rendered,
}

pub(super) struct SpendRespondedSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) lifetime: qr_lifetime::QrLifetime,
    lease: Zeroizing<[u8; HANDLE_BYTES]>,
    binding: Zeroizing<VaultSpendBinding>,
    required: Vec<SignatureLocationV2>,
    response_sha256: Zeroizing<[u8; 32]>,
    render_stage: SpendRenderStage,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct VaultSpendBinding {
    pub handle: VaultNativeToken,
    pub request_id: [u8; 32],
    pub request_digest: [u8; 32],
    pub account_commitment: [u8; 32],
    pub review_hash: [u8; 32],
    pub effect_hash: [u8; 32],
    pub shielded_sighash: [u8; 32],
}

impl Zeroize for VaultSpendBinding {
    fn zeroize(&mut self) {
        self.handle.zeroize();
        self.request_id.zeroize();
        self.request_digest.zeroize();
        self.account_commitment.zeroize();
        self.review_hash.zeroize();
        self.effect_hash.zeroize();
        self.shielded_sighash.zeroize();
    }
}

#[repr(C)]
pub struct VaultSpendScanResult {
    pub status: VaultNativeStatus,
    pub handle: VaultNativeToken,
    pub unique_fragments: u32,
    pub expected_fragments: u32,
}

/// Stable phase/deadline snapshot for the exact active spend token.
/// Phase values are documented in `vault_mobile.h`.
#[repr(C)]
pub struct VaultSpendPhaseResult {
    pub status: VaultNativeStatus,
    pub phase: u32,
    pub lifetime_kind: u32,
    pub remaining_ms: u32,
}

#[repr(C)]
pub struct VaultSpendReviewResult {
    pub status: VaultNativeStatus,
    pub binding: VaultSpendBinding,
    pub review_json: VaultMobileBuffer,
}

#[repr(C)]
pub struct VaultIndependentBatchReviewResult {
    pub status: VaultNativeStatus,
    pub binding: VaultNativeBatchBinding,
    pub review_json: VaultMobileBuffer,
}

impl VaultSpendScanResult {
    pub(super) fn failure(status: VaultNativeStatus) -> Self {
        Self {
            status,
            handle: VaultNativeToken { bytes: [0; 32] },
            unique_fragments: 0,
            expected_fragments: 0,
        }
    }
}

/// Transfers the exact neutral camera owner into the shared sign/batch
/// receiver without refreshing its QR lifetime or changing the selected
/// viewing identity. The caller holds viewing before session, matching the
/// unified-scan lock order.
pub(super) fn adopt_unified_locked(
    viewing: &mut viewing_api::ViewingOwner,
    owner: &mut SessionOwner,
    neutral: VaultNativeToken,
    now: Instant,
) -> Result<VaultNativeToken, VaultNativeStatus> {
    unified_scan_api::validate_transfer_locked(viewing, owner, neutral, now)?;
    let SessionState::UnifiedScan(current) = &owner.state else {
        unreachable!("validated unified scan owner")
    };
    let handle = unified_scan_api::fresh_handle_distinct_from(&[neutral.bytes])?;
    let opened_at = current.opened_at;
    let lifetime = current.lifetime;
    let reassembler = if lifetime.deadline().is_some() {
        UrReassembler::new_requests()
    } else {
        UrReassembler::new_untimed_requests()
    };
    let transferred = unified_scan_api::take_transfer_locked(owner, neutral);
    debug_assert_eq!(transferred.opened_at, opened_at);
    owner.state = SessionState::SpendScanning(SpendScanningSession {
        handle,
        opened_at,
        lifetime,
        reassembler,
    });
    Ok(VaultNativeToken { bytes: handle })
}

impl VaultSpendReviewResult {
    fn failure(status: VaultNativeStatus) -> Self {
        Self {
            status,
            binding: empty_binding(),
            review_json: VaultMobileBuffer::empty(),
        }
    }
}

impl VaultIndependentBatchReviewResult {
    fn failure(status: VaultNativeStatus) -> Self {
        Self {
            status,
            binding: VaultNativeBatchBinding {
                handle: VaultNativeToken { bytes: [0; 32] },
                batch_digest: [0; 32],
                review_hash: [0; 32],
            },
            review_json: VaultMobileBuffer::empty(),
        }
    }
}

fn empty_binding() -> VaultSpendBinding {
    VaultSpendBinding {
        handle: VaultNativeToken { bytes: [0; 32] },
        request_id: [0; 32],
        request_digest: [0; 32],
        account_commitment: [0; 32],
        review_hash: [0; 32],
        effect_hash: [0; 32],
        shielded_sighash: [0; 32],
    }
}

pub(super) fn is_spend_state(state: &SessionState) -> bool {
    matches!(
        state,
        SessionState::SpendScanning(_)
            | SessionState::SpendAwaitingCameraStop(_)
            | SessionState::SpendAwaitingReview(_)
            | SessionState::SpendReviewAuthenticating(_)
            | SessionState::SpendReviewing(_)
            | SessionState::SpendAuthorizing(_)
            | SessionState::SpendSigning(_)
            | SessionState::SpendResponded(_)
    )
}

pub(super) fn active_handle(state: &SessionState) -> Option<[u8; HANDLE_BYTES]> {
    match state {
        SessionState::SpendScanning(value) => Some(value.handle),
        SessionState::SpendAwaitingCameraStop(value) | SessionState::SpendAwaitingReview(value) => {
            Some(value.handle)
        }
        SessionState::SpendReviewAuthenticating(value) => Some(value.handle),
        SessionState::SpendSigning(value) => Some(value.handle),
        SessionState::SpendReviewing(value) => Some(value.handle),
        SessionState::SpendAuthorizing(value) => Some(value.handle),
        SessionState::SpendResponded(value) => Some(value.handle),
        _ => None,
    }
}

/// Returns a route only after typed reassembly has produced an exact request.
/// The family is deliberately unknown while the shared camera is scanning.
pub(super) fn request_profile(state: &SessionState, token: &[u8; HANDLE_BYTES]) -> Option<u32> {
    match state {
        SessionState::SpendAwaitingCameraStop(value) | SessionState::SpendAwaitingReview(value)
            if value.handle == *token =>
        {
            Some(match value.request {
                SpendPreflightRequest::Legacy(_) => 1,
                SpendPreflightRequest::IndependentBatch(_) => 4,
            })
        }
        SessionState::SpendReviewAuthenticating(value) if value.handle == *token => {
            Some(value.profile)
        }
        SessionState::SpendReviewing(value) if value.handle == *token => Some(1),
        SessionState::SpendAuthorizing(value) if value.operation.matches_lease(token) => Some(1),
        SessionState::SpendSigning(value) if *value.lease == *token => Some(1),
        SessionState::SpendResponded(value) if *value.lease == *token => Some(1),
        _ => None,
    }
}

pub(super) fn is_expired(state: &SessionState, now: Instant) -> bool {
    match state {
        SessionState::SpendScanning(value) => value.lifetime.is_expired_at(now),
        SessionState::SpendAwaitingCameraStop(value) | SessionState::SpendAwaitingReview(value) => {
            value.lifetime.is_expired_at(now)
        }
        SessionState::SpendReviewAuthenticating(value) => value.action_deadline <= now,
        SessionState::SpendSigning(value) => value.action_deadline <= now,
        SessionState::SpendReviewing(value) => value.lifetime.is_expired_at(now),
        SessionState::SpendAuthorizing(value) => value.action_deadline <= now,
        SessionState::SpendResponded(value) => value.lifetime.is_expired_at(now),
        _ => false,
    }
}

pub(super) fn phase_snapshot(
    state: &SessionState,
    token: &[u8; HANDLE_BYTES],
    now: Instant,
) -> Option<(u32, u32, u32)> {
    let (matches, phase, lifetime_kind, remaining_ms) = match state {
        SessionState::Receiving(value) if value.kind == scan_worker::Kind::Spend => (
            value.handle == *token,
            1,
            value.lifetime.kind(),
            value.lifetime.remaining_ms_at(now),
        ),
        SessionState::SpendScanning(value) => (
            value.handle == *token,
            1,
            value.lifetime.kind(),
            value.lifetime.remaining_ms_at(now),
        ),
        SessionState::SpendAwaitingCameraStop(value) => (
            value.handle == *token,
            2,
            value.lifetime.kind(),
            value.lifetime.remaining_ms_at(now),
        ),
        SessionState::SpendAwaitingReview(value) => (
            value.handle == *token,
            3,
            value.lifetime.kind(),
            value.lifetime.remaining_ms_at(now),
        ),
        SessionState::SpendReviewAuthenticating(value) => (
            value.handle == *token,
            4,
            qr_lifetime::QR_LIFETIME_TIMED,
            value
                .action_deadline
                .saturating_duration_since(now)
                .as_millis()
                .min(u128::from(u32::MAX)) as u32,
        ),
        SessionState::SpendReviewing(value) => (
            value.handle == *token,
            5,
            value.lifetime.kind(),
            value.lifetime.remaining_ms_at(now),
        ),
        SessionState::SpendAuthorizing(value) => (
            value.operation.matches_lease(token),
            6,
            qr_lifetime::QR_LIFETIME_TIMED,
            value
                .action_deadline
                .saturating_duration_since(now)
                .as_millis()
                .min(u128::from(u32::MAX)) as u32,
        ),
        SessionState::SpendSigning(value) => (
            &*value.lease == token,
            7,
            qr_lifetime::QR_LIFETIME_TIMED,
            value
                .action_deadline
                .saturating_duration_since(now)
                .as_millis()
                .min(u128::from(u32::MAX)) as u32,
        ),
        SessionState::SpendResponded(value) => (
            &*value.lease == token,
            8,
            value.lifetime.kind(),
            value.lifetime.remaining_ms_at(now),
        ),
        SessionState::Reviewing(value)
            if matches!(value.request, PendingRequest::IndependentBatch(_)) =>
        {
            (
                value.handle == *token,
                5,
                value.lifetime.kind(),
                value.lifetime.remaining_ms_at(now),
            )
        }
        _ => return native_api::independent_batch_phase_snapshot(state, token, now),
    };
    if !matches {
        return None;
    }
    Some((phase, lifetime_kind, remaining_ms))
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_spend_phase(token: VaultNativeToken) -> VaultSpendPhaseResult {
    let _network_entry = crate::network_api::entry();
    catch_unwind(AssertUnwindSafe(|| {
        native_api::with_owner(|owner| {
            let now = Instant::now();
            if owner.is_expired(now) {
                owner.state = SessionState::Idle;
                return VaultSpendPhaseResult {
                    status: VaultNativeStatus::Expired,
                    phase: 0,
                    lifetime_kind: 0,
                    remaining_ms: 0,
                };
            }
            match phase_snapshot(&owner.state, &token.bytes, now) {
                Some((phase, lifetime_kind, remaining_ms)) => VaultSpendPhaseResult {
                    status: VaultNativeStatus::Ok,
                    phase,
                    lifetime_kind,
                    remaining_ms,
                },
                None => VaultSpendPhaseResult {
                    status: VaultNativeStatus::InvalidHandle,
                    phase: 0,
                    lifetime_kind: 0,
                    remaining_ms: 0,
                },
            }
        })
        .unwrap_or(VaultSpendPhaseResult {
            status: VaultNativeStatus::Internal,
            phase: 0,
            lifetime_kind: 0,
            remaining_ms: 0,
        })
    }))
    .unwrap_or(VaultSpendPhaseResult {
        status: VaultNativeStatus::Internal,
        phase: 0,
        lifetime_kind: 0,
        remaining_ms: 0,
    })
}

fn pool(value: ReviewPoolV2) -> &'static str {
    match value {
        ReviewPoolV2::Transparent => "transparent",
        ReviewPoolV2::Sapling => "sapling",
        ReviewPoolV2::Orchard => "orchard",
        ReviewPoolV2::Ironwood => "ironwood",
    }
}

fn authorization(value: InputAuthorizationV2) -> &'static str {
    match value {
        InputAuthorizationV2::Required => "required",
        InputAuthorizationV2::PreauthorizedDummy => "preauthorized_dummy",
    }
}

fn output_role(value: OutputRoleV2) -> &'static str {
    match value {
        OutputRoleV2::ExternalPayment => "external_payment",
        OutputRoleV2::OwnedExternalPayment => "owned_external_payment",
        OutputRoleV2::OwnedInternal => "owned_internal",
    }
}

fn address_kind(value: AddressKindV2) -> &'static str {
    match value {
        AddressKindV2::Unified => "unified",
        AddressKindV2::Sapling => "sapling",
        AddressKindV2::Transparent => "transparent",
        AddressKindV2::Tex => "tex",
    }
}

fn receiver_kind(value: ReceiverKindV2) -> &'static str {
    match value {
        ReceiverKindV2::Transparent => "transparent",
        ReceiverKindV2::Sapling => "sapling",
        ReceiverKindV2::Orchard => "orchard",
    }
}

fn memo_kind(value: SpendMemoKindV2) -> &'static str {
    match value {
        SpendMemoKindV2::None => "none",
        SpendMemoKindV2::Empty => "empty",
        SpendMemoKindV2::Text => "text",
        SpendMemoKindV2::Arbitrary => "arbitrary",
    }
}

fn signature_json(value: &SignatureLocationV2) -> Value {
    json!({"pool": pool(value.pool), "action_index": value.action_index})
}

fn balance_json(value: &PoolBalanceV2) -> Value {
    json!({
        "pool": pool(value.pool),
        "input_zat": value.input_zat,
        "output_zat": value.output_zat,
        "net_zat": value.net_zat,
    })
}

fn action_json(value: &ActionCountV2) -> Value {
    json!({"pool": pool(value.pool), "actions": value.actions})
}

fn opaque_zero_output_json(value: &OpaqueZeroOutputCountV2) -> Value {
    json!({"pool": pool(value.pool), "count": value.count})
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

const fn json_pool_rank(pool: JsonPool) -> u8 {
    match pool {
        JsonPool::Transparent => 0,
        JsonPool::Sapling => 1,
        JsonPool::Orchard => 2,
        JsonPool::Ironwood => 3,
    }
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
    address_source: vault_core::spend_v2::AddressSourceV2,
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

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct StrictReviewJson {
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

fn strict_review_json(bytes: &[u8]) -> Result<StrictReviewJson, ()> {
    let value: StrictReviewJson = serde_json::from_slice(bytes).map_err(|_| ())?;
    // This display-only fact is bound by the Rust review hash. Platform
    // adapters must carry it verbatim rather than infer it from addresses.
    let _ = value.change_index_unusual;
    let network_matches = matches!(
        (selected_network(), value.network),
        (NetworkId::Mainnet, JsonNetwork::Mainnet) | (NetworkId::Testnet, JsonNetwork::Testnet)
    );
    let action_total = value.action_counts.iter().try_fold(0u32, |total, item| {
        let _ = item.pool;
        total.checked_add(item.actions)
    });
    let fee_matches = value.fee_overpay_zat
        == value.fee_zat.saturating_sub(value.conventional_fee_zat)
        && value.fee_above_standard == (value.fee_zat > value.conventional_fee_zat)
        && value.conventional_fee_zat
            == vault_core::spend_v2::zip317_rev0_fee(value.resource_usage.total_actions);
    let resources_match = action_total == Some(value.resource_usage.total_actions)
        && usize::try_from(value.resource_usage.required_signatures).ok()
            == Some(value.required_signatures.len())
        && value.resource_usage.signer_pczt_bytes > 0
        && value.resource_usage.review_cbor_bytes > 0;
    let opaque_zero_outputs_match = value.opaque_zero_outputs.len() <= 2
        && value
            .opaque_zero_outputs
            .windows(2)
            .all(|items| json_pool_rank(items[0].pool) < json_pool_rank(items[1].pool))
        && value.opaque_zero_outputs.iter().all(|item| {
            item.count != 0
                && matches!(item.pool, JsonPool::Orchard | JsonPool::Ironwood)
                && value
                    .action_counts
                    .iter()
                    .any(|actions| actions.pool == item.pool && item.count <= actions.actions)
        });
    // These fields are cryptographically derived by `validate_spend_v2`; the
    // adapter still materializes every typed field so malformed or unknown JSON
    // cannot be accepted by a platform parser using this schema.
    for input in &value.inputs {
        let _ = (
            input.pool,
            input.action_index,
            input.value_zat,
            input.authorization,
        );
    }
    for output in &value.outputs {
        let _ = (
            output.pool,
            output.action_index,
            output.role,
            output.address_kind,
            output.receiver_kind,
            output.amount_zat,
            output.memo_kind,
        );
    }
    for balance in &value.pool_balances {
        let _ = (
            balance.pool,
            balance.input_zat,
            balance.output_zat,
            balance.net_zat,
        );
    }
    for signature in &value.required_signatures {
        let _ = (signature.pool, signature.action_index);
    }
    if value.schema_version != 2
        || !network_matches
        || !matches!(value.transaction_version, 5 | 6)
        || value.external_debit_zat > value.external_payment_zat.saturating_add(value.fee_zat)
        || !fee_matches
        || !resources_match
        || !opaque_zero_outputs_match
        || !matches!(value.scope.kind, JsonScopeKind::Single)
        || !is_lower_hex(&value.request_id, Some(32))
        || !is_lower_hex(&value.request_digest, Some(32))
        || !is_lower_hex(&value.review_hash, Some(32))
        || !is_lower_hex(&value.account_commitment, Some(32))
        || !is_lower_hex(&value.effect_hash, Some(32))
        || !is_lower_hex(&value.shielded_sighash, Some(32))
        || value.inputs.iter().any(|input| {
            !is_lower_hex(&input.nullifier, Some(32))
                || !is_lower_hex(&input.randomized_key, Some(32))
                || (input.address_source != vault_core::spend_v2::AddressSourceV2::Standard
                    && (!matches!(input.pool, JsonPool::Ironwood)
                        || !matches!(input.authorization, JsonAuthorization::Required)))
        })
        || value.outputs.iter().any(|output| {
            !is_review_address_text(&output.address)
                || output.receiver_hex.is_empty()
                || !is_lower_hex(&output.receiver_hex, None)
                || output
                    .memo_hex
                    .as_deref()
                    .is_some_and(|memo| !is_lower_hex(memo, None))
        })
    {
        return Err(());
    }
    let _ = (value.consensus_branch_id, value.expiry_height);
    Ok(value)
}

fn encode_review_json(
    review: &SpendReviewV2,
    review_hash: &[u8; 32],
) -> Result<Vec<u8>, VaultNativeStatus> {
    let scope = match &review.scope {
        SpendScopeV2::Single => json!({"kind": "single"}),
        SpendScopeV2::Dependent(_) => return Err(VaultNativeStatus::Unavailable),
    };
    let inputs: Vec<_> = review
        .inputs
        .iter()
        .map(|value| {
            json!({
                "pool": pool(value.pool),
                "action_index": value.action_index,
                "value_zat": value.value_zat,
                "nullifier": hex::encode(value.nullifier),
                "randomized_key": hex::encode(value.randomized_key),
                "authorization": authorization(value.authorization),
                "address_source": value.address_source.as_str(),
            })
        })
        .collect();
    let outputs: Vec<_> = review
        .outputs
        .iter()
        .map(|value| {
            json!({
                "pool": pool(value.pool),
                "action_index": value.action_index,
                "role": output_role(value.role),
                "address_kind": address_kind(value.address_kind),
                "receiver_kind": receiver_kind(value.receiver_kind),
                "address": value.address,
                "receiver_hex": hex::encode(&value.receiver),
                "amount_zat": value.amount_zat,
                "memo_hex": value.memo.as_ref().map(hex::encode),
                "memo_kind": memo_kind(value.memo_kind),
            })
        })
        .collect();
    let value = json!({
        "schema_version": review.schema_version,
        "request_id": hex::encode(review.request_id),
        "request_digest": hex::encode(review.request_digest),
        "review_hash": hex::encode(review_hash),
        "network": match review.network { vault_core::ReviewNetwork::Mainnet => "mainnet", vault_core::ReviewNetwork::Testnet => "testnet" },
        "account_commitment": hex::encode(review.account_commitment),
        "transaction_version": review.transaction_version,
        "consensus_branch_id": review.consensus_branch_id,
        "expiry_height": review.expiry_height,
        "scope": scope,
        "effect_hash": hex::encode(review.effect_hash),
        "shielded_sighash": hex::encode(review.shielded_sighash),
        "inputs": inputs,
        "outputs": outputs,
        "opaque_zero_outputs": review.opaque_zero_outputs.iter().map(opaque_zero_output_json).collect::<Vec<_>>(),
        "pool_balances": review.pool_balances.iter().map(balance_json).collect::<Vec<_>>(),
        "fee_zat": review.fee_zat,
        "conventional_fee_zat": review.conventional_fee_zat,
        "fee_overpay_zat": review.fee_overpay_zat,
        "fee_above_standard": review.fee_above_standard(),
        "change_index_unusual": review.change_index_unusual,
        "external_payment_zat": review.external_payment_zat,
        "external_debit_zat": review.external_debit_zat,
        "required_signatures": review.required_signatures.iter().map(signature_json).collect::<Vec<_>>(),
        "action_counts": review.action_counts.iter().map(action_json).collect::<Vec<_>>(),
        "resource_usage": {
            "signer_pczt_bytes": review.resource_usage.signer_pczt_bytes,
            "total_actions": review.resource_usage.total_actions,
            "required_signatures": review.resource_usage.required_signatures,
            "review_cbor_bytes": review.resource_usage.review_cbor_bytes,
        },
    });
    let bytes = serde_json::to_vec(&value).map_err(|_| VaultNativeStatus::Internal)?;
    if bytes.is_empty() || bytes.len() > MAX_REVIEW_JSON_BYTES || bytes.len() > MAX_OUTPUT_BYTES {
        return Err(VaultNativeStatus::ResponseLimit);
    }
    strict_review_json(&bytes).map_err(|_| VaultNativeStatus::Internal)?;
    Ok(bytes)
}

#[derive(Clone, Copy)]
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

struct RoundInputs<'a>(&'a [vault_core::spend_v2::SpendInputV2]);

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

struct RoundOutputs<'a>(&'a [vault_core::spend_v2::SpendOutputV2]);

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

struct RoundPoolBalances<'a>(&'a [PoolBalanceV2]);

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

struct RoundOpaqueZeroOutputCounts<'a>(&'a [OpaqueZeroOutputCountV2]);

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

struct RoundSignatures<'a>(&'a [SignatureLocationV2]);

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

struct RoundActionCounts<'a>(&'a [ActionCountV2]);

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
    source: &'a SpendReviewV2,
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
    fn new(review: &'a SpendReviewV2, review_hash: [u8; 32]) -> Self {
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

fn round_projection_preflight(review: &SpendReviewV2) -> Result<(), VaultNativeStatus> {
    if review.schema_version != 3 || !matches!(review.scope, SpendScopeV2::Single) {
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
    max_qr_side: Option<usize>,
    qr_payload_bytes: Option<usize>,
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

#[path = "spend_api/voting.rs"]
mod voting;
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
                            ReviewPoolV2::Transparent => JsonPool::Transparent,
                            ReviewPoolV2::Sapling => JsonPool::Sapling,
                            ReviewPoolV2::Orchard => JsonPool::Orchard,
                            ReviewPoolV2::Ironwood => JsonPool::Ironwood,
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
                    || (input.address_source != vault_core::spend_v2::AddressSourceV2::Standard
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

fn binding(handle: [u8; 32], request: &ValidatedSpendV2) -> VaultSpendBinding {
    VaultSpendBinding {
        handle: VaultNativeToken { bytes: handle },
        request_id: *request.request_id().as_bytes(),
        request_digest: *request.request_digest().as_bytes(),
        account_commitment: request.review().account_commitment,
        review_hash: *request.review_hash().as_bytes(),
        effect_hash: *request.effect_hash(),
        shielded_sighash: *request.shielded_sighash(),
    }
}

fn observed(value: VaultSpendBinding) -> SpendReviewBinding {
    SpendReviewBinding::from_bytes(
        value.request_id,
        value.request_digest,
        value.review_hash,
        value.effect_hash,
        value.shielded_sighash,
    )
}

fn map_begin(error: BeginError) -> VaultNativeStatus {
    match error {
        BeginError::BindingMismatch => VaultNativeStatus::BindingMismatch,
        BeginError::EntropyUnavailable => VaultNativeStatus::Unavailable,
    }
}

fn clear_exact_claim(owner: &mut SessionOwner, handle: [u8; 32]) {
    if matches!(active_handle(&owner.state), Some(current) if current == handle) {
        owner.state = SessionState::Idle;
    }
}

fn abort_authorizing_lease(owner: &mut SessionOwner, lease: VaultNativeToken) -> VaultNativeStatus {
    let matches = matches!(
        &owner.state,
        SessionState::SpendAuthorizing(value) if value.operation.matches_lease(&lease.bytes)
    );
    if matches {
        owner.state = SessionState::Idle;
        VaultNativeStatus::Ok
    } else {
        VaultNativeStatus::InvalidLease
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_spend_scan_begin() -> VaultSpendScanResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| {
        native_api::with_owner(|owner| {
            owner.clear_expired(Instant::now());
            if !owner.is_idle() || vault_api::has_draft(Instant::now()) {
                return Err(VaultNativeStatus::Pending);
            }
            let handle = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
            let opened_at = Instant::now();
            let lifetime = qr_lifetime::QrLifetime::capture_at(opened_at, SCAN_TIMEOUT)?;
            let reassembler = if lifetime.deadline().is_some() {
                UrReassembler::new_requests()
            } else {
                UrReassembler::new_untimed_requests()
            };
            owner.state = SessionState::SpendScanning(SpendScanningSession {
                handle,
                opened_at,
                lifetime,
                reassembler,
            });
            Ok(handle)
        })?
    }))
    .unwrap_or(Err(VaultNativeStatus::Internal));
    match result {
        Ok(handle) => VaultSpendScanResult {
            status: VaultNativeStatus::Ok,
            handle: VaultNativeToken { bytes: handle },
            unique_fragments: 0,
            expected_fragments: 0,
        },
        Err(status) => VaultSpendScanResult::failure(status),
    }
}

fn scan_transport_failure(error: vault_protocol::Error) -> VaultNativeStatus {
    use vault_protocol::Error as E;
    match error {
        E::UnsupportedRequest | E::UnsupportedMessageKind(_) | E::InvalidUrType => {
            VaultNativeStatus::UnsupportedRequest
        }
        E::ResourceLimit
        | E::PcztTooLarge(_)
        | E::EnvelopeTooLarge(_)
        | E::IndependentBatchPcztBytes(_)
        | E::UrFragmentTooLarge(_)
        | E::UniqueFragmentLimit
        | E::IngestAttemptLimit
        | E::CumulativeByteLimit => VaultNativeStatus::ResourceLimit,
        E::FragmentDataLimit(value) if value > vault_protocol::MAX_FRAGMENT_DATA_BYTES => {
            VaultNativeStatus::ResourceLimit
        }
        E::FragmentCountLimit(value) if value > vault_protocol::MAX_FRAGMENT_COUNT => {
            VaultNativeStatus::ResourceLimit
        }
        E::SequenceNumberLimit(value) if value > vault_protocol::MAX_SEQUENCE_NUMBER => {
            VaultNativeStatus::ResourceLimit
        }
        E::ClaimedMessageLength(value) if value as usize > vault_protocol::MAX_UR_PAYLOAD_BYTES => {
            VaultNativeStatus::ResourceLimit
        }
        E::SessionTimedOut => VaultNativeStatus::Expired,
        _ => VaultNativeStatus::InvalidInput,
    }
}

fn scan_preflight_failure(error: vault_core::spend_v2::SpendError) -> VaultNativeStatus {
    use vault_core::spend_v2::SpendError as E;
    match error {
        E::ResourceBytes(_)
        | E::ResourceCollections
        | E::ResourceActions
        | E::ResourceSignatures
        | E::ResourceReviewItems
        | E::ResourceReviewBytes
        | E::ResourceAddress => VaultNativeStatus::ResourceLimit,
        E::UnsupportedSapling => VaultNativeStatus::UnsupportedSapling,
        E::ConsensusBranchExpiry => VaultNativeStatus::ConsensusBranchExpiry,
        E::NetworkMismatch => VaultNativeStatus::NetworkMismatch,
        E::AccountMismatch
        | E::SeedMismatch
        | E::ReviewBinding
        | E::InvalidCommitment(_)
        | E::TransparentInput(_) => VaultNativeStatus::BindingMismatch,
        E::Signing(_) | E::MissingSignature { .. } => VaultNativeStatus::SigningFailed,
        _ => VaultNativeStatus::InvalidInput,
    }
}

/// # Safety
/// For a nonzero in-range length, `fragment` must remain valid, readable, and
/// unchanged for `len` bytes during this call, with no concurrent mutation. An
/// out-of-range length is never read and may use a null pointer, so native
/// adapters can reject it without copying input.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_spend_scan_frame(
    handle: VaultNativeToken,
    fragment: *const u8,
    len: usize,
) -> VaultSpendScanResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| {
        let now = Instant::now();
        let (claim, mut detached) =
            scan_worker::Claim::take(handle.bytes, scan_worker::Kind::Spend, now)?;
        #[cfg(test)]
        scan_worker::before_validation();
        // SAFETY: Preserve the input validity contract for this synchronous call.
        let computed = unsafe { scan_frame_detached(&mut detached, handle, fragment, len, now) };
        let state = std::mem::take(&mut detached.state);
        claim.publish(state, Instant::now())?;
        computed
    }))
    .unwrap_or(Err(VaultNativeStatus::Internal));
    match result {
        Ok((status, unique_fragments, expected_fragments)) => VaultSpendScanResult {
            status,
            handle,
            unique_fragments,
            expected_fragments,
        },
        Err(status) => VaultSpendScanResult::failure(status),
    }
}

// This helper owns only a local session; it never acquires OWNER.
unsafe fn scan_frame_detached(
    owner: &mut SessionOwner,
    handle: VaultNativeToken,
    fragment: *const u8,
    len: usize,
    now: Instant,
) -> Result<(VaultNativeStatus, u32, u32), VaultNativeStatus> {
    if is_expired(&owner.state, now) {
        owner.state = SessionState::Idle;
        return Err(VaultNativeStatus::Expired);
    }
    let SessionState::SpendScanning(session) = &owner.state else {
        return Err(VaultNativeStatus::InvalidHandle);
    };
    if session.handle != handle.bytes {
        return Err(VaultNativeStatus::InvalidHandle);
    }
    let SessionState::SpendScanning(mut session) =
        std::mem::replace(&mut owner.state, SessionState::Idle)
    else {
        unreachable!()
    };
    if len > vault_protocol::MAX_UR_FRAGMENT_BYTES {
        return Err(VaultNativeStatus::ResourceLimit);
    }
    if fragment.is_null() || len == 0 {
        return Err(VaultNativeStatus::InvalidInput);
    }
    // SAFETY: The non-null pointer and in-range length were checked, and
    // the caller contract keeps this region valid and unchanged without
    // concurrent mutation.
    let fragment = std::str::from_utf8(unsafe { std::slice::from_raw_parts(fragment, len) })
        .map_err(|_| VaultNativeStatus::InvalidInput)?;
    if !matches!(
        vault_protocol::ur_message_type(fragment),
        vault_protocol::UrMessageType::SignRequest | vault_protocol::UrMessageType::BatchRequest
    ) {
        return Err(crate::unsupported_request_status(fragment));
    }
    let elapsed = now.saturating_duration_since(session.opened_at);
    match session.reassembler.receive(fragment, elapsed) {
        Ok(ReceiveStatus::Incomplete {
            unique_fragments,
            expected_fragments,
        })
        | Ok(ReceiveStatus::Duplicate {
            unique_fragments,
            expected_fragments,
        }) => {
            owner.state = SessionState::SpendScanning(session);
            Ok((
                VaultNativeStatus::Pending,
                unique_fragments as u32,
                expected_fragments,
            ))
        }
        Ok(ReceiveStatus::Complete(Message::SigningRequest(request))) => {
            if request.network != selected_network() {
                return Err(VaultNativeStatus::NetworkMismatch);
            }
            let request = preflight_spend_v2(
                SpendPolicyV2::provisional_exact(
                    selected_network(),
                    crate::branch_admission::branch_for_pczts([request.pczt()])
                        .map_err(crate::branch_admission::failure)?,
                ),
                request,
            )
            .map_err(scan_preflight_failure)?;
            owner.state = SessionState::SpendAwaitingCameraStop(SpendPreflightSession {
                handle: handle.bytes,
                opened_at: now,
                lifetime: session.lifetime.fresh_phase(REVIEW_TIMEOUT)?,
                request: SpendPreflightRequest::Legacy(request),
            });
            Ok((VaultNativeStatus::Ok, 0, 0))
        }
        Ok(ReceiveStatus::Complete(Message::IndependentBatchRequest(request))) => {
            if request.network != selected_network() {
                return Err(VaultNativeStatus::NetworkMismatch);
            }
            owner.state = SessionState::SpendAwaitingCameraStop(SpendPreflightSession {
                handle: handle.bytes,
                opened_at: now,
                lifetime: session.lifetime.fresh_phase(REVIEW_TIMEOUT)?,
                request: SpendPreflightRequest::IndependentBatch(request),
            });
            Ok((VaultNativeStatus::Ok, 0, 0))
        }
        Ok(ReceiveStatus::Complete(_)) => Err(VaultNativeStatus::UnsupportedRequest),
        Err(error) => Err(scan_transport_failure(error)),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_spend_camera_stopped(handle: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(AssertUnwindSafe(|| {
        native_api::with_owner(|owner| {
            let now = Instant::now();
            if is_expired(&owner.state, now) {
                owner.state = SessionState::Idle;
                return VaultNativeStatus::Expired;
            }
            let SessionState::SpendAwaitingCameraStop(value) = &owner.state else {
                return VaultNativeStatus::InvalidHandle;
            };
            if value.handle != handle.bytes {
                return VaultNativeStatus::InvalidHandle;
            }
            let SessionState::SpendAwaitingCameraStop(mut value) =
                std::mem::replace(&mut owner.state, SessionState::Idle)
            else {
                unreachable!()
            };
            value.opened_at = now;
            value.lifetime = match &value.request {
                SpendPreflightRequest::Legacy(_) => value.lifetime.fresh_phase(REVIEW_TIMEOUT),
                SpendPreflightRequest::IndependentBatch(_) => {
                    value.lifetime.fresh_phase(REVIEW_TIMEOUT)
                }
            }
            .unwrap_or(value.lifetime);
            owner.state = SessionState::SpendAwaitingReview(value);
            VaultNativeStatus::Ok
        })
        .unwrap_or(VaultNativeStatus::Internal)
    }))
    .unwrap_or(VaultNativeStatus::Internal)
}

fn validate_review(
    handle: VaultNativeToken,
) -> Result<(VaultSpendBinding, Vec<u8>), VaultNativeStatus> {
    let request = native_api::with_owner(|owner| {
        let now = Instant::now();
        if is_expired(&owner.state, now) {
            owner.state = SessionState::Idle;
            return Err(VaultNativeStatus::Expired);
        }
        let SessionState::SpendAwaitingReview(value) = &owner.state else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        if value.handle != handle.bytes {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        let lifetime = value.lifetime;
        let SessionState::SpendAwaitingReview(value) = std::mem::replace(
            &mut owner.state,
            SessionState::SpendReviewAuthenticating(SpendClaimSession {
                handle: handle.bytes,
                lifetime,
                action_deadline: lifetime.bounded_action_deadline(AUTH_TIMEOUT)?,
                profile: 1,
            }),
        ) else {
            unreachable!()
        };
        Ok(value.request)
    })??;
    let snapshot = match viewing_api::snapshot() {
        Ok(snapshot) => snapshot,
        Err(status) => {
            let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle.bytes));
            return Err(status);
        }
    };
    let result = match request {
        SpendPreflightRequest::Legacy(request) => {
            let account = snapshot.identity.signing_account().account_context();
            if request.account_commitment() != account.account_commitment() {
                let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle.bytes));
                return Err(VaultNativeStatus::BindingMismatch);
            }
            request.validate(account).map_err(scan_preflight_failure)
        }
        SpendPreflightRequest::IndependentBatch(_) => Err(VaultNativeStatus::BindingMismatch),
    };
    let validated = match result {
        Ok(value) => value,
        Err(status) => {
            let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle.bytes));
            return Err(status);
        }
    };
    let policy =
        crate::one_time_policy::Claim::for_review(validated.review()).inspect_err(|_| {
            let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle.bytes));
        })?;
    let binding = binding(handle.bytes, &validated);
    let projected_frames =
        match display::spend_response_fragment_count(&binding, validated.required_signatures()) {
            Ok(value) => value,
            Err(_) => {
                let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle.bytes));
                return Err(VaultNativeStatus::ResourceLimit);
            }
        };
    if projected_frames > display::MAX_SPEND_RESPONSE_FRAMES {
        let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle.bytes));
        return Err(VaultNativeStatus::ResourceLimit);
    }
    let review_json = match encode_review_json(validated.review(), &binding.review_hash) {
        Ok(value) => value,
        Err(status) => {
            let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle.bytes));
            return Err(status);
        }
    };
    viewing_api::with_publication_fence(snapshot.generation, |owner, current| {
        if let Err(status) = policy.check() {
            clear_exact_claim(owner, handle.bytes);
            return Err(status);
        }
        if !current {
            clear_exact_claim(owner, handle.bytes);
            return Err(VaultNativeStatus::ViewingStale);
        }
        let now = Instant::now();
        if is_expired(&owner.state, now) {
            owner.state = SessionState::Idle;
            return Err(VaultNativeStatus::Expired);
        }
        let SessionState::SpendReviewAuthenticating(claim) = &owner.state else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        if claim.handle != handle.bytes {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        owner.state = SessionState::SpendReviewing(Box::new(SpendReviewSession {
            handle: handle.bytes,
            lifetime: claim.lifetime.fresh_phase(REVIEW_TIMEOUT)?,
            viewing_generation: snapshot.generation,
            request: validated,
            policy,
        }));
        Ok(())
    })??;
    Ok((binding, review_json))
}

fn validate_independent_batch_review(
    handle: VaultNativeToken,
) -> Result<(VaultNativeBatchBinding, Vec<u8>), VaultNativeStatus> {
    let (request, lifetime) = native_api::with_owner(|owner| {
        let now = Instant::now();
        if is_expired(&owner.state, now) {
            owner.state = SessionState::Idle;
            return Err(VaultNativeStatus::Expired);
        }
        let SessionState::SpendAwaitingReview(value) = &owner.state else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        if value.handle != handle.bytes
            || !matches!(value.request, SpendPreflightRequest::IndependentBatch(_))
        {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        let lifetime = value.lifetime;
        let SessionState::SpendAwaitingReview(value) = std::mem::replace(
            &mut owner.state,
            SessionState::SpendReviewAuthenticating(SpendClaimSession {
                handle: handle.bytes,
                lifetime,
                action_deadline: lifetime.bounded_action_deadline(AUTH_TIMEOUT)?,
                profile: 4,
            }),
        ) else {
            unreachable!()
        };
        let SpendPreflightRequest::IndependentBatch(request) = value.request else {
            unreachable!()
        };
        Ok((request, lifetime))
    })??;

    let snapshot = viewing_api::snapshot().inspect_err(|_| {
        let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle.bytes));
    })?;
    let policy = IndependentBatchPolicy::exact(
        selected_network(),
        crate::branch_admission::branch_for_pczts(request.items.iter().map(|item| item.pczt()))
            .map_err(crate::branch_admission::failure)?,
    );
    let validated =
        validate_independent_batch_request(policy, &request, snapshot.identity.signing_account())
            .map_err(independent_batch_validation_status)
            .inspect_err(|_| {
                let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle.bytes));
            })?;
    let projected_response = validated
        .response_projection(400)
        .map_err(|_| VaultNativeStatus::ResourceLimit)
        .inspect_err(|_| {
            let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle.bytes));
        })?;
    if projected_response.fragment_count() > display::MAX_SPEND_RESPONSE_FRAMES {
        let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle.bytes));
        return Err(VaultNativeStatus::ResourceLimit);
    }
    let binding = VaultNativeBatchBinding {
        handle,
        batch_digest: *validated.batch_digest().as_bytes(),
        review_hash: *validated.review_hash(),
    };
    let review_lifetime = lifetime.fresh_phase(REVIEW_TIMEOUT).inspect_err(|_| {
        let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle.bytes));
    })?;
    let review_json = serialize_json(&IndependentBatchReviewResponse {
        ok: true,
        handle: hex::encode(handle.bytes),
        profile: "independent_transaction_batch_v1",
        review: validated.review().into(),
        batch_digest: hex::encode(binding.batch_digest),
        review_hash: hex::encode(binding.review_hash),
        lifetime: review_lifetime.as_json(),
    })
    .map_err(|_| VaultNativeStatus::Internal)
    .inspect_err(|_| {
        let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle.bytes));
    })?;

    viewing_api::with_publication_fence(snapshot.generation, |owner, current| {
        if !current {
            clear_exact_claim(owner, handle.bytes);
            return Err(VaultNativeStatus::ViewingStale);
        }
        let SessionState::SpendReviewAuthenticating(claim) = &owner.state else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        if claim.handle != handle.bytes || claim.profile != 4 {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        owner.state = SessionState::Reviewing(PendingSession {
            handle: handle.bytes,
            lifetime: review_lifetime,
            viewing_generation: snapshot.generation,
            request: PendingRequest::IndependentBatch(validated),
        });
        Ok(())
    })??;
    Ok((binding, review_json))
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_independent_batch_review(
    handle: VaultNativeToken,
) -> VaultIndependentBatchReviewResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| {
        validate_independent_batch_review(handle)
    }))
    .unwrap_or_else(|_| {
        let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle.bytes));
        Err(VaultNativeStatus::Internal)
    });
    match result {
        Ok((binding, review_json)) => VaultIndependentBatchReviewResult {
            status: VaultNativeStatus::Ok,
            binding,
            review_json: into_buffer(review_json),
        },
        Err(status) => VaultIndependentBatchReviewResult::failure(status),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_spend_review(handle: VaultNativeToken) -> VaultSpendReviewResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| validate_review(handle))).unwrap_or_else(|_| {
        let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle.bytes));
        Err(VaultNativeStatus::Internal)
    });
    match result {
        Ok((binding, review_json)) => VaultSpendReviewResult {
            status: VaultNativeStatus::Ok,
            binding,
            review_json: into_buffer(review_json),
        },
        Err(status) => VaultSpendReviewResult::failure(status),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_spend_begin(binding: VaultSpendBinding) -> VaultNativeLeaseResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| {
        let generation = native_api::with_owner(|owner| match &owner.state {
            SessionState::SpendReviewing(value) if value.handle == binding.handle.bytes => {
                Ok(value.viewing_generation)
            }
            _ => Err(VaultNativeStatus::InvalidHandle),
        })??;
        viewing_api::with_publication_fence(generation, |owner, current| {
            if !current {
                if matches!(&owner.state, SessionState::SpendReviewing(value)
                    if value.handle == binding.handle.bytes)
                {
                    owner.state = SessionState::Idle;
                }
                return Err(VaultNativeStatus::ViewingStale);
            }
            let now = Instant::now();
            if is_expired(&owner.state, now) {
                owner.state = SessionState::Idle;
                return Err(VaultNativeStatus::Expired);
            }
            let SessionState::SpendReviewing(value) = &owner.state else {
                return Err(VaultNativeStatus::InvalidHandle);
            };
            if value.handle != binding.handle.bytes {
                return Err(VaultNativeStatus::InvalidHandle);
            }
            if value.request.review().account_commitment != binding.account_commitment {
                return Err(VaultNativeStatus::BindingMismatch);
            }
            value.policy.check()?;
            let SessionState::SpendReviewing(value) =
                std::mem::replace(&mut owner.state, SessionState::Idle)
            else {
                unreachable!()
            };
            let value = *value;
            let required = value.request.required_signatures().to_vec();
            let operation =
                NativeSpendOperation::begin(value.request, observed(binding)).map_err(map_begin)?;
            let lease = *operation.lease_bytes();
            owner.state = SessionState::SpendAuthorizing(Box::new(SpendAuthorizingSession {
                handle: binding.handle.bytes,
                lifetime: value.lifetime,
                action_deadline: value.lifetime.bounded_action_deadline(AUTH_TIMEOUT)?,
                viewing_generation: generation,
                operation,
                policy: value.policy,
                binding: Zeroizing::new(binding),
                required,
            }));
            Ok(VaultNativeToken { bytes: lease })
        })?
    }))
    .unwrap_or(Err(VaultNativeStatus::Internal));
    match result {
        Ok(lease) => VaultNativeLeaseResult {
            status: VaultNativeStatus::Ok,
            lease,
        },
        Err(status) => VaultNativeLeaseResult::failure(status),
    }
}

fn finish_spend(
    lease: VaultNativeToken,
    payload: &[u8],
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    let generation = native_api::with_owner(|owner| match &owner.state {
        SessionState::SpendAuthorizing(value) if value.operation.matches_lease(&lease.bytes) => {
            Ok(value.viewing_generation)
        }
        _ => Err(VaultNativeStatus::InvalidLease),
    })??;
    let (authorization, operation) =
        viewing_api::take_selected_authorization(generation, |owner| {
            let now = Instant::now();
            if is_expired(&owner.state, now) {
                owner.state = SessionState::Idle;
                return Err(VaultNativeStatus::Expired);
            }
            let SessionState::SpendAuthorizing(value) = &owner.state else {
                return Err(VaultNativeStatus::InvalidLease);
            };
            if !value.operation.matches_lease(&lease.bytes) {
                return Err(VaultNativeStatus::InvalidLease);
            }
            value.policy.check()?;
            let SessionState::SpendAuthorizing(value) =
                std::mem::replace(&mut owner.state, SessionState::Idle)
            else {
                unreachable!()
            };
            let value = *value;
            let handle = value.handle;
            owner.state = SessionState::SpendSigning(SpendSigningSession {
                handle,
                lifetime: value.lifetime,
                action_deadline: value.action_deadline,
                lease: Zeroizing::new(lease.bytes),
                binding: value.binding,
                required: value.required,
            });
            Ok((handle, value.operation, value.policy))
        })?;
    let (handle, operation, policy) = operation?;
    let material = match vault_api::selected_material(payload) {
        Ok(material) => material,
        Err(status) => {
            let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle));
            return Err(status);
        }
    };
    let fresh_identity = match authorization.passphrase() {
        Some(passphrase) => material.process_viewing_identity_with_passphrase(passphrase),
        None => material.process_viewing_identity(),
    };
    let fresh_identity = match fresh_identity {
        Ok(identity) => identity,
        Err(_) => {
            drop(material);
            let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle));
            return Err(VaultNativeStatus::SigningFailed);
        }
    };
    if !authorization.matches_identity(&fresh_identity) {
        drop(material);
        let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle));
        return Err(VaultNativeStatus::BindingMismatch);
    }
    if !viewing_api::selected_authorization_is_current(&authorization)? {
        drop(material);
        let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle));
        return Err(VaultNativeStatus::ViewingStale);
    }
    let response = match authorization.passphrase() {
        Some(passphrase) => material
            .finish_spend_with_passphrase(operation, &lease.bytes, passphrase)
            .map(Message::SigningResponse),
        None => material
            .finish_spend(operation, &lease.bytes)
            .map(Message::SigningResponse),
    }
    .map_err(|_| VaultNativeStatus::SigningFailed);
    drop(material);
    let encoded = response.and_then(|message| {
        message
            .encode()
            .map(Zeroizing::new)
            .map_err(|_| VaultNativeStatus::ResponseLimit)
    });
    let response = match encoded {
        Ok(value) if !value.is_empty() && value.len() <= MAX_OUTPUT_BYTES => value,
        Ok(_) => {
            let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle));
            return Err(VaultNativeStatus::ResponseLimit);
        }
        Err(status) => {
            let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle));
            return Err(status);
        }
    };
    viewing_api::publish_selected_authorization(&authorization, |owner, current| {
        if let Err(status) = policy.check() {
            clear_exact_claim(owner, handle);
            return Err(status);
        }
        if !current {
            clear_exact_claim(owner, handle);
            return Err(VaultNativeStatus::ViewingStale);
        }
        let now = Instant::now();
        if is_expired(&owner.state, now) {
            owner.state = SessionState::Idle;
            return Err(VaultNativeStatus::Expired);
        }
        let SessionState::SpendSigning(claim) = &owner.state else {
            return Err(VaultNativeStatus::InvalidLease);
        };
        if claim.handle != handle || *claim.lease != lease.bytes {
            return Err(VaultNativeStatus::InvalidLease);
        }
        let SessionState::SpendSigning(claim) =
            std::mem::replace(&mut owner.state, SessionState::Idle)
        else {
            unreachable!()
        };
        owner.state = SessionState::SpendResponded(SpendRespondedSession {
            handle,
            lifetime: claim.lifetime.fresh_phase(RESPONSE_TIMEOUT)?,
            lease: Zeroizing::new(lease.bytes),
            binding: claim.binding,
            required: claim.required,
            response_sha256: Zeroizing::new(Sha256::digest(response.as_slice()).into()),
            render_stage: SpendRenderStage::Ready,
        });
        Ok(())
    })??;
    Ok(response)
}

/// # Safety
/// `payload` must be the borrowed 80-byte protected record and remain valid,
/// readable, and unchanged during this call, with no concurrent mutation. The
/// native caller clears it after return.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_custody_spend_finish(
    lease: VaultNativeToken,
    payload: *const u8,
    len: usize,
) -> VaultNativeFinishResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| {
        if payload.is_null() || len != vault_core::native_vault::PAYLOAD_BYTES {
            return Err(VaultNativeStatus::InvalidInput);
        }
        // SAFETY: The exact length and non-null pointer were checked, and the
        // caller contract keeps this payload valid and unchanged without
        // concurrent mutation.
        finish_spend(lease, unsafe { std::slice::from_raw_parts(payload, len) })
    }))
    .unwrap_or_else(|_| {
        let _ = native_api::with_owner(|owner| {
            if abort_authorizing_lease(owner, lease) != VaultNativeStatus::Ok
                && matches!(&owner.state, SessionState::SpendSigning(value) if *value.lease == lease.bytes)
            {
                owner.state = SessionState::Idle;
            }
        });
        Err(VaultNativeStatus::Internal)
    });
    match result {
        Ok(mut response) => VaultNativeFinishResult {
            status: VaultNativeStatus::Ok,
            response: into_buffer(std::mem::take(&mut *response)),
        },
        Err(status) => VaultNativeFinishResult::failure(status),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_spend_status(lease: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(AssertUnwindSafe(|| {
        native_api::with_owner(|owner| {
            let now = Instant::now();
            if is_expired(&owner.state, now) {
                owner.state = SessionState::Idle;
                return VaultNativeStatus::Expired;
            }
            match &owner.state {
                SessionState::SpendAuthorizing(value)
                    if value.operation.matches_lease(&lease.bytes) =>
                {
                    VaultNativeStatus::Ok
                }
                SessionState::SpendSigning(value) if *value.lease == lease.bytes => {
                    VaultNativeStatus::Pending
                }
                SessionState::SpendResponded(value) if *value.lease == lease.bytes => {
                    VaultNativeStatus::Ok
                }
                _ => VaultNativeStatus::InvalidLease,
            }
        })
        .unwrap_or(VaultNativeStatus::Internal)
    }))
    .unwrap_or(VaultNativeStatus::Internal)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_spend_rollback(
    lease: VaultNativeToken,
) -> native_api::VaultNativeRollbackResult {
    let _network_entry = crate::network_api::entry();
    catch_unwind(AssertUnwindSafe(|| {
        let generation = match native_api::with_owner(|owner| match &owner.state {
            SessionState::SpendAuthorizing(value)
                if value.operation.matches_lease(&lease.bytes) =>
            {
                Ok(value.viewing_generation)
            }
            _ => Err(VaultNativeStatus::InvalidLease),
        }) {
            Ok(Ok(value)) => value,
            Ok(Err(status)) | Err(status) => {
                return native_api::VaultNativeRollbackResult::failure(status);
            }
        };
        match viewing_api::with_publication_fence(generation, |owner, current| {
            if !current {
                if matches!(&owner.state, SessionState::SpendAuthorizing(value)
                    if value.operation.matches_lease(&lease.bytes))
                {
                    owner.state = SessionState::Idle;
                }
                return Err(VaultNativeStatus::ViewingStale);
            }
            let now = Instant::now();
            if is_expired(&owner.state, now) {
                owner.state = SessionState::Idle;
                return Err(VaultNativeStatus::Expired);
            }
            let SessionState::SpendAuthorizing(value) = &owner.state else {
                return Err(VaultNativeStatus::InvalidLease);
            };
            if !value.operation.matches_lease(&lease.bytes) {
                return Err(VaultNativeStatus::InvalidLease);
            }
            let SessionState::SpendAuthorizing(value) =
                std::mem::replace(&mut owner.state, SessionState::Idle)
            else {
                unreachable!()
            };
            let value = *value;
            let lifetime = value.lifetime;
            owner.state = SessionState::SpendReviewing(Box::new(SpendReviewSession {
                handle: value.handle,
                lifetime,
                viewing_generation: value.viewing_generation,
                request: value.operation.into_reviewed_request(),
                policy: value.policy,
            }));
            Ok(native_api::VaultNativeRollbackResult {
                status: VaultNativeStatus::Ok,
                lifetime_kind: lifetime.kind(),
                remaining_ms: lifetime.remaining_ms_at(now),
            })
        }) {
            Ok(Ok(result)) => result,
            Ok(Err(status)) | Err(status) => native_api::VaultNativeRollbackResult::failure(status),
        }
    }))
    .unwrap_or_else(|_| native_api::VaultNativeRollbackResult::failure(VaultNativeStatus::Internal))
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_spend_abort(lease: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    if viewing_api::cleanup_if_poisoned() {
        return VaultNativeStatus::Internal;
    }
    catch_unwind(AssertUnwindSafe(|| {
        native_api::with_owner(|owner| {
            let matches = match &owner.state {
                SessionState::SpendAuthorizing(value) => {
                    value.operation.matches_lease(&lease.bytes)
                }
                SessionState::SpendSigning(value) => *value.lease == lease.bytes,
                SessionState::SpendResponded(value) => *value.lease == lease.bytes,
                _ => false,
            };
            if matches {
                owner.state = SessionState::Idle;
                VaultNativeStatus::Ok
            } else {
                VaultNativeStatus::InvalidLease
            }
        })
        .unwrap_or(VaultNativeStatus::Internal)
    }))
    .unwrap_or(VaultNativeStatus::Internal)
}

/// Converts the exact completed schema-2 response into bounded QR display JSON
/// once. It has no key access and cannot restart signing.
///
/// # Safety
/// `input` must remain valid, readable, and unchanged for `len` bytes during
/// this call, with no concurrent mutation.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_spend_render_response(
    lease: VaultNativeToken,
    input: *const u8,
    len: usize,
) -> VaultNativeDisplayResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len == 0 || len > MAX_SPEND_RESPONSE_DISPLAY_INPUT {
            return Err(VaultNativeStatus::InvalidInput);
        }
        // SAFETY: Null and bounds were checked above, and the caller contract
        // keeps this region valid and unchanged without concurrent mutation.
        let response = Zeroizing::new(unsafe { std::slice::from_raw_parts(input, len) }.to_vec());
        let fingerprint: [u8; 32] = Sha256::digest(response.as_slice()).into();
        let (binding, required, lifetime) = native_api::with_owner(|owner| {
            let now = Instant::now();
            if is_expired(&owner.state, now) {
                owner.state = SessionState::Idle;
                return Err(VaultNativeStatus::Expired);
            }
            let SessionState::SpendResponded(value) = &mut owner.state else {
                return Err(VaultNativeStatus::InvalidLease);
            };
            if *value.lease != lease.bytes {
                return Err(VaultNativeStatus::InvalidLease);
            }
            if *value.response_sha256 != fingerprint {
                return Err(VaultNativeStatus::BindingMismatch);
            }
            if value.render_stage != SpendRenderStage::Ready {
                return Err(if value.render_stage == SpendRenderStage::Rendering {
                    VaultNativeStatus::Pending
                } else {
                    VaultNativeStatus::InvalidLease
                });
            }
            value.render_stage = SpendRenderStage::Rendering;
            Ok((*value.binding, value.required.clone(), value.lifetime))
        })??;
        let output = display::spend_response_display(&response, &binding, &required)
        .map_err(|_| VaultNativeStatus::ResponseLimit);
        match output {
            Ok(output)
                if !output.is_empty() && output.len() <= display::MAX_SPEND_DISPLAY_BYTES =>
            {
                native_api::with_owner(|owner| {
                    let now = Instant::now();
                    if is_expired(&owner.state, now) {
                        owner.state = SessionState::Idle;
                        return Err(VaultNativeStatus::Expired);
                    }
                    let SessionState::SpendResponded(value) = &mut owner.state else {
                        return Err(VaultNativeStatus::InvalidLease);
                    };
                    if *value.lease != lease.bytes
                        || value.render_stage != SpendRenderStage::Rendering
                    {
                        return Err(VaultNativeStatus::InvalidLease);
                    }
                    value.render_stage = SpendRenderStage::Rendered;
                    Ok(())
                })??;
                Ok((output, lifetime))
            }
            Ok(_) => {
                let _ = native_api::with_owner(|owner| {
                    if matches!(&owner.state, SessionState::SpendResponded(value) if *value.lease == lease.bytes) {
                        owner.state = SessionState::Idle;
                    }
                });
                Err(VaultNativeStatus::ResponseLimit)
            }
            Err(status) => {
                let _ = native_api::with_owner(|owner| {
                    if matches!(&owner.state, SessionState::SpendResponded(value) if *value.lease == lease.bytes) {
                        owner.state = SessionState::Idle;
                    }
                });
                Err(status)
            }
        }
    }))
    .unwrap_or_else(|_| {
        let _ = native_api::with_owner(|owner| {
            if matches!(&owner.state, SessionState::SpendResponded(value) if *value.lease == lease.bytes) {
                owner.state = SessionState::Idle;
            }
        });
        Err(VaultNativeStatus::Internal)
    });
    match result {
        Ok((display, lifetime)) => VaultNativeDisplayResult {
            status: VaultNativeStatus::Ok,
            display: into_buffer(display),
            lifetime_kind: lifetime.kind(),
            remaining_ms: lifetime.remaining_ms(),
        },
        Err(status) => VaultNativeDisplayResult {
            status,
            display: VaultMobileBuffer::empty(),
            lifetime_kind: 0,
            remaining_ms: 0,
        },
    }
}

#[cfg(test)]
mod actual_producer_tests;

#[cfg(test)]
mod tests {
    use super::*;
    use vault_core::native_vault::{VaultDraft, WORD_COUNT};
    use vault_protocol::{
        AccountCommitment, ActionSignature, MAX_ACTION_SIGNATURES, Message, PoolId, RequestDigest,
        RequestId, ReviewHash, SigningRequest, SigningResponse, encode_ur_fragments,
    };

    fn vault_material() -> vault_core::native_vault::VaultMaterial {
        let mut words = [0; WORD_COUNT];
        words[23] = 102;
        let draft = VaultDraft::restore_for_network(&words, NetworkId::Mainnet).unwrap();
        let answers = Zeroizing::new(
            draft
                .confirmation_positions()
                .map(|position| words[position as usize]),
        );
        draft.confirm(answers.as_slice()).unwrap()
    }

    fn other_vault_payload() -> Zeroizing<Vec<u8>> {
        let mut draft = VaultDraft::generate_for_network(NetworkId::Mainnet).unwrap();
        let words = draft.word_indices().unwrap();
        let answers = Zeroizing::new(
            draft
                .confirmation_positions()
                .map(|position| words[position as usize]),
        );
        draft.check_confirmation(answers.as_slice()).unwrap();
        Zeroizing::new(
            draft
                .confirm(answers.as_slice())
                .unwrap()
                .protected_payload()
                .unwrap()
                .to_vec(),
        )
    }

    fn request() -> vault_protocol::SigningRequest {
        let bytes = match selected_network() {
            NetworkId::Testnet => {
                include_bytes!("../../../fixtures/native-vault/request.cbor").as_slice()
            }
            NetworkId::Mainnet => crate::tests::selected_vault_wires().1.as_slice(),
        };
        let Message::SigningRequest(request) =
            Message::decode_for_ur_type(vault_protocol::UrMessageType::SignRequest.as_str(), bytes)
                .unwrap()
        else {
            panic!("kind-2 request")
        };
        request
    }

    fn paired_request() -> vault_protocol::SigningRequest {
        let request = request();
        let paired = vault_material().account_export().unwrap();
        SigningRequest::new(
            request.request_id,
            request.network,
            paired.account_commitment,
            request.into_pczt(),
        )
        .unwrap()
    }

    fn scan_and_review_request(request: SigningRequest) -> VaultSpendReviewResult {
        let begun = vault_spend_scan_begin();
        let mut scanned = VaultNativeStatus::Pending;
        for fragment in encode_ur_fragments(&Message::SigningRequest(request)).unwrap() {
            scanned = unsafe {
                vault_spend_scan_frame(begun.handle, fragment.as_ptr(), fragment.len()).status
            };
        }
        assert_eq!(scanned, VaultNativeStatus::Ok);
        assert_eq!(
            vault_spend_camera_stopped(begun.handle),
            VaultNativeStatus::Ok
        );
        let reviewed = vault_custody_spend_review(begun.handle);
        assert_eq!(reviewed.status, VaultNativeStatus::Ok);
        reviewed
    }

    fn scan_and_review_with_installed_viewing(payload: &[u8]) -> VaultSpendReviewResult {
        crate::install_viewing_for_test(payload);
        scan_and_review_request(request())
    }

    fn open_hidden_context(payload: &[u8], first: &[u8], confirmation: &[u8]) -> VaultNativeToken {
        let begun = crate::vault_passphrase_context_begin();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        let first_ptr = if first.is_empty() {
            std::ptr::null()
        } else {
            first.as_ptr()
        };
        let confirmation_ptr = if confirmation.is_empty() {
            std::ptr::null()
        } else {
            confirmation.as_ptr()
        };
        assert_eq!(
            unsafe {
                crate::vault_passphrase_context_submit(
                    begun.context,
                    first_ptr,
                    first.len(),
                    confirmation_ptr,
                    confirmation.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            unsafe {
                crate::vault_custody_passphrase_context_prepare(
                    begun.context,
                    payload.as_ptr(),
                    payload.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            crate::vault_passphrase_context_commit(begun.context),
            VaultNativeStatus::Ok
        );
        begun.context
    }

    #[test]
    fn empty_hidden_context_uses_selected_spend_finish_and_restores_base() {
        let _process_owner = lock_process_owner_for_test();
        let payload = vault_material().protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        let hidden = open_hidden_context(payload.as_slice(), b"", b"");

        let reviewed = scan_and_review_with_installed_viewing(payload.as_slice());
        let approved = vault_spend_begin(reviewed.binding);
        assert_eq!(approved.status, VaultNativeStatus::Ok);
        unsafe { vault_mobile_free(reviewed.review_json) };
        let finished =
            unsafe { vault_custody_spend_finish(approved.lease, payload.as_ptr(), payload.len()) };
        assert_eq!(finished.status, VaultNativeStatus::Ok);
        unsafe { vault_mobile_free(finished.response) };

        let close = crate::vault_passphrase_context_close_begin();
        assert_eq!(close.status, VaultNativeStatus::Ok);
        assert_eq!(close.close.bytes, hidden.bytes);
        assert_eq!(
            crate::vault_passphrase_context_close_commit(close.close),
            VaultNativeStatus::Ok
        );

        let reviewed = scan_and_review_with_installed_viewing(payload.as_slice());
        let approved = vault_spend_begin(reviewed.binding);
        assert_eq!(approved.status, VaultNativeStatus::Ok);
        unsafe { vault_mobile_free(reviewed.review_json) };
        let finished =
            unsafe { vault_custody_spend_finish(approved.lease, payload.as_ptr(), payload.len()) };
        assert_eq!(finished.status, VaultNativeStatus::Ok);
        unsafe { vault_mobile_free(finished.response) };
    }

    #[test]
    fn authorization_rollback_restores_spend_review_with_a_fresh_lease() {
        let _process_owner = lock_process_owner_for_test();
        let payload = vault_material().protected_payload().unwrap();
        let reviewed = scan_and_review_with_installed_viewing(payload.as_slice());
        let binding = reviewed.binding;
        let first = vault_spend_begin(binding);
        assert_eq!(first.status, VaultNativeStatus::Ok);
        unsafe { vault_mobile_free(reviewed.review_json) };

        let rollback = vault_spend_rollback(first.lease);
        assert_eq!(rollback.status, VaultNativeStatus::Ok);
        assert_eq!(rollback.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);
        assert_eq!(rollback.remaining_ms, 0);
        assert_eq!(
            vault_spend_status(first.lease),
            VaultNativeStatus::InvalidLease
        );

        let second = vault_spend_begin(binding);
        assert_eq!(second.status, VaultNativeStatus::Ok);
        assert_ne!(second.lease.bytes, first.lease.bytes);
        assert_eq!(
            vault_spend_rollback(first.lease).status,
            VaultNativeStatus::InvalidLease
        );
        assert_eq!(vault_spend_abort(second.lease), VaultNativeStatus::Ok);
    }

    #[test]
    fn nfkd_hidden_context_signs_and_finalizes_the_original_spend() {
        let _process_owner = lock_process_owner_for_test();
        let material = vault_material();
        let payload = material.protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        let context = open_hidden_context(payload.as_slice(), "Café".as_bytes(), b"Cafe\xcc\x81");
        let passphrase =
            vault_core::passphrase::NativePassphrase::from_utf8("Café".as_bytes().to_vec().into())
                .unwrap();
        let account = material
            .account_export_with_passphrase(&passphrase)
            .unwrap();
        let seed = hex::decode(concat!(
            "2027607ffd9ff66d6d1eac724af639883bf55433dc21e063afa8678d970e8c8f1",
            "a6bb0904839814b4ea9dabed4f88f532c92209c2dcde33ce7161d89b2095df1"
        ))
        .unwrap();
        let fixture = vault_test_host::fixture::build_independent_batch_item_for_seed_and_network(
            &seed,
            0,
            true,
            selected_network(),
        )
        .unwrap();
        let request = SigningRequest::new(
            RequestId::new([0x64; 32]),
            selected_network(),
            account.account_commitment,
            fixture.signer_pczt.clone(),
        )
        .unwrap();
        let reviewed = scan_and_review_request(request.clone());
        let review_hash = ReviewHash::new(reviewed.binding.review_hash);
        let approved = vault_spend_begin(reviewed.binding);
        assert_eq!(approved.status, VaultNativeStatus::Ok);
        unsafe { vault_mobile_free(reviewed.review_json) };
        let finished =
            unsafe { vault_custody_spend_finish(approved.lease, payload.as_ptr(), payload.len()) };
        assert_eq!(finished.status, VaultNativeStatus::Ok);
        let response_wire = unsafe {
            std::slice::from_raw_parts(finished.response.data, finished.response.len).to_vec()
        };
        unsafe { vault_mobile_free(finished.response) };
        let Message::SigningResponse(response) = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::SignResponse.as_str(),
            &response_wire,
        )
        .unwrap() else {
            panic!("kind-3 response")
        };
        let finalized = vault_test_host::finalization::verify_and_finalize(
            &fixture.proven_pczt,
            &request,
            review_hash,
            &response,
        )
        .unwrap();
        assert_eq!(finalized.effect_hash, fixture.effect_hash);
        assert_eq!(finalized.txid, fixture.effect_hash);
        assert_eq!(vault_spend_abort(approved.lease), VaultNativeStatus::Ok);

        let reviewed = scan_and_review_request(request);
        let approved = vault_spend_begin(reviewed.binding);
        assert_eq!(approved.status, VaultNativeStatus::Ok);
        unsafe { vault_mobile_free(reviewed.review_json) };
        let foreign = other_vault_payload();
        let rejected =
            unsafe { vault_custody_spend_finish(approved.lease, foreign.as_ptr(), foreign.len()) };
        assert_eq!(rejected.status, VaultNativeStatus::BindingMismatch);
        assert!(rejected.response.data.is_null());
        assert_eq!(rejected.response.len, 0);
        let close = crate::vault_passphrase_context_close_begin();
        assert_eq!(close.status, VaultNativeStatus::Ok);
        assert_eq!(close.close.bytes, context.bytes);
        assert_eq!(
            crate::vault_passphrase_context_close_commit(close.close),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn hidden_spend_rejects_a_wrong_fresh_record_without_output() {
        let _process_owner = lock_process_owner_for_test();
        let payload = vault_material().protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        let context = open_hidden_context(payload.as_slice(), b"", b"");
        let reviewed = scan_and_review_with_installed_viewing(payload.as_slice());
        let approved = vault_spend_begin(reviewed.binding);
        assert_eq!(approved.status, VaultNativeStatus::Ok);
        unsafe { vault_mobile_free(reviewed.review_json) };
        let foreign = other_vault_payload();
        let rejected =
            unsafe { vault_custody_spend_finish(approved.lease, foreign.as_ptr(), foreign.len()) };
        assert_eq!(rejected.status, VaultNativeStatus::BindingMismatch);
        assert!(rejected.response.data.is_null());
        assert_eq!(rejected.response.len, 0);
        assert_eq!(
            vault_spend_status(approved.lease),
            VaultNativeStatus::InvalidLease
        );
        let close = crate::vault_passphrase_context_close_begin();
        assert_eq!(close.status, VaultNativeStatus::Ok);
        assert_eq!(close.close.bytes, context.bytes);
        assert_eq!(
            crate::vault_passphrase_context_close_commit(close.close),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn closing_hidden_before_spend_take_retires_only_that_lease() {
        let _process_owner = lock_process_owner_for_test();
        let payload = vault_material().protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        let context = open_hidden_context(payload.as_slice(), b"", b"");
        let reviewed = scan_and_review_with_installed_viewing(payload.as_slice());
        let approved = vault_spend_begin(reviewed.binding);
        assert_eq!(approved.status, VaultNativeStatus::Ok);
        unsafe { vault_mobile_free(reviewed.review_json) };
        let close = crate::vault_passphrase_context_close_begin();
        assert_eq!(close.status, VaultNativeStatus::Ok);
        assert_eq!(close.close.bytes, context.bytes);
        let rejected =
            unsafe { vault_custody_spend_finish(approved.lease, payload.as_ptr(), payload.len()) };
        assert_eq!(rejected.status, VaultNativeStatus::InvalidLease);
        assert!(rejected.response.data.is_null());
        assert_eq!(rejected.response.len, 0);
        assert_eq!(
            crate::vault_passphrase_context_close_commit(close.close),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn invalidating_hidden_before_spend_take_returns_no_response() {
        let _process_owner = lock_process_owner_for_test();
        let payload = vault_material().protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        open_hidden_context(payload.as_slice(), b"", b"");
        let reviewed = scan_and_review_with_installed_viewing(payload.as_slice());
        let approved = vault_spend_begin(reviewed.binding);
        assert_eq!(approved.status, VaultNativeStatus::Ok);
        unsafe { vault_mobile_free(reviewed.review_json) };
        assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Ok);
        let rejected =
            unsafe { vault_custody_spend_finish(approved.lease, payload.as_ptr(), payload.len()) };
        assert_eq!(rejected.status, VaultNativeStatus::InvalidLease);
        assert!(rejected.response.data.is_null());
        assert_eq!(rejected.response.len, 0);
    }

    #[test]
    fn real_viewing_generation_is_required_at_approval_and_finish() {
        let _process_owner = lock_process_owner_for_test();
        let payload = vault_material().protected_payload().unwrap();

        let reviewed = scan_and_review_with_installed_viewing(payload.as_slice());
        assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Ok);
        assert_eq!(
            vault_spend_begin(reviewed.binding).status,
            VaultNativeStatus::InvalidHandle
        );
        unsafe { vault_mobile_free(reviewed.review_json) };

        crate::install_viewing_for_test(payload.as_slice());
        let reviewed = scan_and_review_with_installed_viewing(payload.as_slice());
        let approved = vault_spend_begin(reviewed.binding);
        assert_eq!(approved.status, VaultNativeStatus::Ok);
        unsafe { vault_mobile_free(reviewed.review_json) };
        assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Ok);
        let finished =
            unsafe { vault_custody_spend_finish(approved.lease, payload.as_ptr(), payload.len()) };
        assert_eq!(finished.status, VaultNativeStatus::InvalidLease);
        assert_eq!(
            vault_spend_status(approved.lease),
            VaultNativeStatus::InvalidLease
        );
    }

    #[test]
    fn wrong_network_precedes_pczt_branch_discovery_and_retires_the_native_scan() {
        let _process_owner = lock_process_owner_for_test();
        let original = request();
        let other = match selected_network() {
            NetworkId::Mainnet => NetworkId::Testnet,
            NetworkId::Testnet => NetworkId::Mainnet,
        };
        let wrong = SigningRequest::new(
            original.request_id,
            other,
            original.account_commitment,
            b"not a PCZT".to_vec(),
        )
        .unwrap();
        let scan = vault_spend_scan_begin();
        assert_eq!(scan.status, VaultNativeStatus::Ok);
        let mut status = VaultNativeStatus::Pending;
        for frame in encode_ur_fragments(&Message::SigningRequest(wrong)).unwrap() {
            status =
                unsafe { vault_spend_scan_frame(scan.handle, frame.as_ptr(), frame.len()) }.status;
        }
        assert_eq!(status, VaultNativeStatus::NetworkMismatch);
        assert_eq!(
            vault_spend_phase(scan.handle).status,
            VaultNativeStatus::InvalidHandle
        );
        let fresh = vault_spend_scan_begin();
        assert_eq!(fresh.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_native_cancel_handle(fresh.handle),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn scan_resource_failure_clears_only_the_matching_owner_and_allows_recovery() {
        let _process_owner = lock_process_owner_for_test();
        let frames = encode_ur_fragments(&Message::SigningRequest(request())).unwrap();
        let (_, body) = frames[0]
            .strip_prefix("ur:vv-sign-request/")
            .unwrap()
            .split_once('/')
            .unwrap();
        let over_parts = format!("ur:vv-sign-request/1-129/{body}").into_bytes();
        let oversized = vec![b'a'; vault_protocol::MAX_UR_FRAGMENT_BYTES + 1];
        for fragment in [over_parts, oversized] {
            let scan = vault_spend_scan_begin();
            assert_eq!(scan.status, VaultNativeStatus::Ok);
            let mut foreign = scan.handle;
            foreign.bytes[0] ^= 1;
            let rejected =
                unsafe { vault_spend_scan_frame(foreign, fragment.as_ptr(), fragment.len()) };
            assert_eq!(rejected.status, VaultNativeStatus::InvalidHandle);
            assert_eq!(vault_spend_phase(scan.handle).phase, 1);
            let rejected =
                unsafe { vault_spend_scan_frame(scan.handle, fragment.as_ptr(), fragment.len()) };
            assert_eq!(rejected.status, VaultNativeStatus::ResourceLimit);
            assert_eq!(rejected.handle.bytes, [0; 32]);
            assert_eq!(
                (rejected.unique_fragments, rejected.expected_fragments),
                (0, 0)
            );
            assert_eq!(
                vault_spend_phase(scan.handle).status,
                VaultNativeStatus::InvalidHandle
            );

            let fresh = vault_spend_scan_begin();
            assert_eq!(fresh.status, VaultNativeStatus::Ok);
            assert_ne!(fresh.handle.bytes, scan.handle.bytes);
            for fragment in &frames {
                unsafe { vault_spend_scan_frame(fresh.handle, fragment.as_ptr(), fragment.len()) };
            }
            assert_eq!(vault_spend_phase(fresh.handle).phase, 2);
            native_api::with_owner(|owner| owner.state = SessionState::Idle).unwrap();
        }
        let scan = vault_spend_scan_begin();
        let rejected = unsafe {
            vault_spend_scan_frame(
                scan.handle,
                std::ptr::null(),
                vault_protocol::MAX_UR_FRAGMENT_BYTES + 1,
            )
        };
        assert_eq!(rejected.status, VaultNativeStatus::ResourceLimit);
        assert_eq!(
            vault_spend_phase(scan.handle).status,
            VaultNativeStatus::InvalidHandle
        );
    }

    #[test]
    fn zero_or_inconsistent_transport_metadata_is_malformed_not_a_resource_limit() {
        use vault_protocol::Error as E;
        for error in [
            E::FragmentCountLimit(0),
            E::FragmentDataLimit(0),
            E::SequenceNumberLimit(0),
            E::ClaimedMessageLength(0),
            E::ClaimedMessageLength(100),
            E::InvalidUrFraming,
        ] {
            assert_eq!(
                scan_transport_failure(error),
                VaultNativeStatus::InvalidInput
            );
        }
        for error in [
            E::FragmentCountLimit(129),
            E::FragmentDataLimit(1537),
            E::SequenceNumberLimit(1025),
            E::ClaimedMessageLength(vault_protocol::MAX_UR_PAYLOAD_BYTES as u32 + 1),
            E::UniqueFragmentLimit,
            E::IngestAttemptLimit,
            E::CumulativeByteLimit,
        ] {
            assert_eq!(
                scan_transport_failure(error),
                VaultNativeStatus::ResourceLimit
            );
        }
        assert_eq!(
            scan_preflight_failure(vault_core::spend_v2::SpendError::ResourceAddress),
            VaultNativeStatus::ResourceLimit
        );
    }

    #[test]
    fn malformed_pczt_is_rejected_without_reporting_a_resource_limit() {
        let _process_owner = lock_process_owner_for_test();
        let request = request();
        let request = SigningRequest::new(
            request.request_id,
            request.network,
            request.account_commitment,
            b"not a PCZT".to_vec(),
        )
        .unwrap();
        let scan = vault_spend_scan_begin();
        let mut status = VaultNativeStatus::Pending;
        for frame in encode_ur_fragments(&Message::SigningRequest(request)).unwrap() {
            status =
                unsafe { vault_spend_scan_frame(scan.handle, frame.as_ptr(), frame.len()) }.status;
        }
        assert_eq!(status, VaultNativeStatus::InvalidInput);
        assert_eq!(
            vault_spend_phase(scan.handle).status,
            VaultNativeStatus::InvalidHandle
        );
    }

    #[test]
    #[ignore = "writes the public native spend-review presentation fixture"]
    fn export_public_spend_review_artifact() {
        let _guard = crate::global_c_abi_test_guard();
        let output = std::path::PathBuf::from(
            std::env::var_os("VAULT_SPEND_REVIEW_EXPORT_PATH")
                .expect("VAULT_SPEND_REVIEW_EXPORT_PATH"),
        );
        assert!(!output.exists(), "fixture destination must be fresh");
        let mut words = [0; WORD_COUNT];
        words[23] = 102;
        let material = VaultDraft::restore_for_network(&words, NetworkId::Mainnet)
            .unwrap()
            .complete_restore()
            .unwrap();
        let payload = material.protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        let generation = [1; 32];
        // SAFETY: Public fixture buffers remain readable for these native calls.
        let begun =
            unsafe { crate::vault_network_switch_begin(2, generation.as_ptr(), generation.len()) };
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        assert_eq!(
            unsafe {
                crate::vault_network_switch_prepare(begun.token, payload.as_ptr(), payload.len())
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            crate::vault_network_switch_commit(begun.token),
            VaultNativeStatus::Ok
        );
        let context = VaultDraft::restore_for_network(&words, NetworkId::Testnet)
            .unwrap()
            .complete_restore()
            .unwrap()
            .into_review_context()
            .unwrap();
        let Message::SigningRequest(request) = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::SignRequest.as_str(),
            include_bytes!("../../../fixtures/native-vault/request.cbor"),
        )
        .unwrap() else {
            panic!("public signing request")
        };
        let validated = vault_core::spend_v2::validate_spend_v2(
            SpendPolicyV2::provisional(NetworkId::Testnet),
            &request,
            &context,
            SpendScopeV2::Single,
        )
        .unwrap();
        let json =
            encode_review_json(validated.review(), validated.review_hash().as_bytes()).unwrap();
        std::fs::write(output, json).unwrap();
    }

    #[test]
    fn keyless_preflight_private_review_and_native_finish_share_one_binding() {
        let _process_owner = crate::global_c_abi_test_guard();
        let material = vault_material();
        let payload = material.protected_payload().unwrap();
        let preflight =
            preflight_spend_v2(SpendPolicyV2::provisional(selected_network()), request()).unwrap();
        let context = vault_api::selected_material(payload.as_slice())
            .unwrap()
            .into_review_context()
            .unwrap();
        let validated = preflight.validate(&context).unwrap();
        let handle = [0x71; 32];
        let binding = binding(handle, &validated);
        let review_json = encode_review_json(validated.review(), &binding.review_hash).unwrap();
        let review: Value = serde_json::from_slice(&review_json).unwrap();
        if selected_network() == NetworkId::Testnet {
            let golden: Value =
                serde_json::from_slice(include_bytes!("../test-fixtures/spend-v2-review.json"))
                    .unwrap();
            assert_eq!(review, golden);
            assert_eq!(review_json, serde_json::to_vec(&golden).unwrap());
        }
        assert_eq!(review["schema_version"], 2);
        assert_eq!(review["scope"]["kind"], "single");
        assert_eq!(review["fee_zat"], review["conventional_fee_zat"]);
        assert_eq!(review["fee_overpay_zat"], 0);
        assert_eq!(review["request_id"].as_str().unwrap().len(), 64);
        assert_eq!(review["outputs"].as_array().unwrap().len(), 2);
        assert!(review["outputs"].as_array().unwrap().iter().all(|output| {
            output["receiver_hex"].is_string()
                && (output["memo_hex"].is_null() || output["memo_hex"].is_string())
        }));
        for mutation in [
            {
                let mut value = review.clone();
                value.as_object_mut().unwrap().remove("fee_above_standard");
                value
            },
            {
                let mut value = review.clone();
                value["fee_above_standard"] = json!("false");
                value
            },
            {
                let mut value = review.clone();
                value["fee_above_standard"] = json!(true);
                value
            },
            {
                let mut value = review.clone();
                value["inputs"][0]
                    .as_object_mut()
                    .unwrap()
                    .remove("address_source");
                value
            },
            {
                let mut value = review.clone();
                value["inputs"][0]["address_source"] = json!("otivk");
                value
            },
            {
                let mut value = review.clone();
                value["inputs"][0]["address_source"] = json!(16);
                value
            },
            {
                let mut value = review.clone();
                value["unknown"] = json!(true);
                value
            },
            {
                let mut value = review.clone();
                value["outputs"][0]["unknown"] = json!(true);
                value
            },
            {
                let mut value = review.clone();
                value["request_id"] = json!("AA".repeat(32));
                value
            },
            {
                let mut value = review.clone();
                value["outputs"][0]["role"] = json!("host_owned");
                value
            },
            {
                let mut value = review.clone();
                value["outputs"][0]["address"] =
                    json!("x".repeat(vault_core::MAX_REVIEW_ADDRESS_BYTES + 1));
                value
            },
            {
                let mut value = review.clone();
                value["outputs"][0]["address"] = json!("not printable\n");
                value
            },
        ] {
            assert!(strict_review_json(&serde_json::to_vec(&mutation).unwrap()).is_err());
        }

        let operation = NativeSpendOperation::begin(validated, observed(binding)).unwrap();
        let lease = *operation.lease_bytes();
        let response = vault_api::selected_material(payload.as_slice())
            .unwrap()
            .finish_spend(operation, &lease)
            .unwrap();
        assert_eq!(response.request_id.as_bytes(), &binding.request_id);
        assert_eq!(response.request_digest.as_bytes(), &binding.request_digest);
        assert_eq!(response.review_hash.as_bytes(), &binding.review_hash);
        assert_eq!(response.signatures.len(), 1);
    }

    #[test]
    fn camera_ack_is_required_before_protected_review_state() {
        let _process_owner = crate::global_c_abi_test_guard();
        let now = Instant::now();
        let handle = [0x29; 32];
        let mut owner = SessionOwner {
            state: SessionState::SpendScanning(SpendScanningSession {
                handle,
                opened_at: now,
                lifetime: qr_lifetime::QrLifetime::capture(SCAN_TIMEOUT).unwrap(),
                reassembler: UrReassembler::new(),
            }),
            ..SessionOwner::default()
        };
        let fragments = encode_ur_fragments(&Message::SigningRequest(request())).unwrap();
        for fragment in fragments {
            let SessionState::SpendScanning(mut scan) =
                std::mem::replace(&mut owner.state, SessionState::Idle)
            else {
                panic!("scan state")
            };
            match scan.reassembler.receive(&fragment, Duration::ZERO).unwrap() {
                ReceiveStatus::Incomplete { .. } | ReceiveStatus::Duplicate { .. } => {
                    owner.state = SessionState::SpendScanning(scan);
                }
                ReceiveStatus::Complete(Message::SigningRequest(request)) => {
                    owner.state = SessionState::SpendAwaitingCameraStop(SpendPreflightSession {
                        handle,
                        opened_at: now,
                        lifetime: qr_lifetime::QrLifetime::capture(REVIEW_TIMEOUT).unwrap(),
                        request: SpendPreflightRequest::Legacy(
                            preflight_spend_v2(
                                SpendPolicyV2::provisional(selected_network()),
                                request,
                            )
                            .unwrap(),
                        ),
                    });
                }
                ReceiveStatus::Complete(_) => panic!("wrong message"),
            }
        }
        assert!(matches!(
            owner.state,
            SessionState::SpendAwaitingCameraStop(_)
        ));
        let SessionState::SpendAwaitingCameraStop(value) =
            std::mem::replace(&mut owner.state, SessionState::Idle)
        else {
            unreachable!()
        };
        owner.state = SessionState::SpendAwaitingReview(value);
        assert!(matches!(owner.state, SessionState::SpendAwaitingReview(_)));
    }

    #[test]
    fn timed_public_native_flow_gives_ordinary_review_and_response_fresh_lifetimes() {
        let _process_owner = lock_process_owner_for_test();
        let policy = qr_lifetime::vault_qr_lifetime_policy_set(qr_lifetime::QR_LIFETIME_TIMED);
        assert_eq!(policy.status, VaultNativeStatus::Ok);
        let material = vault_material();
        let payload = material.protected_payload().unwrap();
        let begun = vault_spend_scan_begin();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        let phase = vault_spend_phase(begun.handle);
        assert_eq!(phase.status, VaultNativeStatus::Ok);
        assert_eq!(phase.phase, 1);
        assert_eq!(phase.lifetime_kind, qr_lifetime::QR_LIFETIME_TIMED);
        assert!((119_000..=120_000).contains(&phase.remaining_ms));
        assert_eq!(
            vault_spend_phase(VaultNativeToken { bytes: [0x99; 32] }).status,
            VaultNativeStatus::InvalidHandle
        );
        native_api::with_owner(|owner| {
            let SessionState::SpendScanning(value) = &mut owner.state else {
                panic!("scan owner")
            };
            value
                .lifetime
                .set_deadline_for_test(Instant::now() + Duration::from_secs(60));
        })
        .unwrap();
        let mut scanned = VaultNativeStatus::Pending;
        for fragment in encode_ur_fragments(&Message::SigningRequest(paired_request())).unwrap() {
            let result =
                unsafe { vault_spend_scan_frame(begun.handle, fragment.as_ptr(), fragment.len()) };
            scanned = result.status;
        }
        assert_eq!(scanned, VaultNativeStatus::Ok);
        let awaiting_camera = vault_spend_phase(begun.handle);
        assert_eq!(awaiting_camera.phase, 2);
        assert!((299_000..=300_000).contains(&awaiting_camera.remaining_ms));
        assert_eq!(
            vault_spend_camera_stopped(begun.handle),
            VaultNativeStatus::Ok
        );
        let awaiting_review = vault_spend_phase(begun.handle);
        assert_eq!(awaiting_review.phase, 3);
        assert!((299_000..=300_000).contains(&awaiting_review.remaining_ms));
        crate::install_viewing_for_test(payload.as_slice());
        let reviewed = vault_custody_spend_review(begun.handle);
        assert_eq!(reviewed.status, VaultNativeStatus::Ok);
        let reviewing = vault_spend_phase(begun.handle);
        assert_eq!(reviewing.phase, 5);
        assert!((299_000..=300_000).contains(&reviewing.remaining_ms));
        assert!(!reviewed.review_json.data.is_null());
        assert!(reviewed.review_json.len <= MAX_REVIEW_JSON_BYTES);
        unsafe { vault_mobile_free(reviewed.review_json) };

        let approved = vault_spend_begin(reviewed.binding);
        assert_eq!(approved.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_spend_phase(begun.handle).status,
            VaultNativeStatus::InvalidHandle
        );
        assert_eq!(vault_spend_phase(approved.lease).phase, 6);
        let finished =
            unsafe { vault_custody_spend_finish(approved.lease, payload.as_ptr(), payload.len()) };
        assert_eq!(finished.status, VaultNativeStatus::Ok);
        let responded = vault_spend_phase(approved.lease);
        assert_eq!(responded.phase, 8);
        assert!((119_000..=120_000).contains(&responded.remaining_ms));
        let response_bytes = unsafe {
            std::slice::from_raw_parts(finished.response.data, finished.response.len).to_vec()
        };
        let Message::SigningResponse(response) = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::SignResponse.as_str(),
            &response_bytes,
        )
        .unwrap() else {
            panic!("kind-3 response")
        };
        assert_eq!(response.request_id.as_bytes(), &reviewed.binding.request_id);
        assert_eq!(
            response.request_digest.as_bytes(),
            &reviewed.binding.request_digest
        );
        assert_eq!(
            response.review_hash.as_bytes(),
            &reviewed.binding.review_hash
        );
        let displayed = unsafe {
            vault_spend_render_response(
                approved.lease,
                response_bytes.as_ptr(),
                response_bytes.len(),
            )
        };
        assert_eq!(displayed.status, VaultNativeStatus::Ok);
        assert!(!displayed.display.data.is_null());
        assert!(displayed.display.len <= display::MAX_SPEND_DISPLAY_BYTES);
        unsafe { vault_mobile_free(displayed.display) };
        unsafe { vault_mobile_free(finished.response) };
        assert_eq!(vault_spend_abort(approved.lease), VaultNativeStatus::Ok);
        native_api::with_owner(|owner| assert!(matches!(owner.state, SessionState::Idle))).unwrap();
    }

    #[test]
    fn ordinary_review_selects_only_the_exact_account_commitment() {
        let _process_owner = lock_process_owner_for_test();
        let material = vault_material();
        let payload = material.protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());

        let historical = scan_and_review_request(request());
        assert_eq!(historical.status, VaultNativeStatus::Ok);
        unsafe { vault_mobile_free(historical.review_json) };
        native_api::with_owner(|owner| owner.state = SessionState::Idle).unwrap();

        let request = request();
        let foreign = SigningRequest::new(
            request.request_id,
            request.network,
            vault_protocol::AccountCommitment::new([0x91; 32]),
            request.into_pczt(),
        )
        .unwrap();
        let begun = vault_spend_scan_begin();
        for fragment in encode_ur_fragments(&Message::SigningRequest(foreign)).unwrap() {
            let _ =
                unsafe { vault_spend_scan_frame(begun.handle, fragment.as_ptr(), fragment.len()) };
        }
        assert_eq!(
            vault_spend_camera_stopped(begun.handle),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_custody_spend_review(begun.handle).status,
            VaultNativeStatus::BindingMismatch
        );
        native_api::with_owner(|owner| assert!(matches!(owner.state, SessionState::Idle))).unwrap();
    }

    #[test]
    fn protected_account_export_works_on_the_selected_network() {
        let _process_owner = lock_process_owner_for_test();
        let material = vault_material();
        let payload = material.protected_payload().unwrap();
        let historical = material.account_export().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        let exported = crate::export_api::export_for_test(1);
        assert_eq!(exported.status, VaultNativeStatus::Ok);
        let bytes = unsafe {
            std::slice::from_raw_parts(exported.response.data, exported.response.len).to_vec()
        };
        let Message::AccountExport(account) =
            Message::decode_for_ur_type(UrMessageType::Account.as_str(), &bytes).unwrap()
        else {
            panic!("account export")
        };
        assert_eq!(account.account_commitment, historical.account_commitment);
        assert_eq!(account.canonical_ufvk, historical.canonical_ufvk);
        assert_eq!(account.seed_fingerprint, historical.seed_fingerprint);
        let rendered = unsafe { vault_custody_render_account(bytes.as_ptr(), bytes.len()) };
        assert_eq!(rendered.status, VaultNativeStatus::Ok);
        let display = unsafe {
            std::slice::from_raw_parts(rendered.display.data, rendered.display.len).to_vec()
        };
        let display_json: Value = serde_json::from_slice(&display).unwrap();
        assert_eq!(display_json["kind"], "account");
        assert!(display_json.get("accountCommitment").is_none());
        assert!(display_json.get("seedFingerprint").is_none());
        assert!(display_json.get("transparentAccountPubkey").is_none());
        unsafe {
            vault_mobile_free(rendered.display);
            vault_mobile_free(exported.response);
        }
    }

    #[test]
    fn maximum_signature_response_reaches_qr_rendering() {
        let _process_owner = lock_process_owner_for_test();
        let lease = VaultNativeToken { bytes: [0x81; 32] };
        let binding = VaultSpendBinding {
            handle: VaultNativeToken { bytes: [0x80; 32] },
            request_id: [0x11; 32],
            request_digest: [0x22; 32],
            account_commitment: [0x33; 32],
            review_hash: [0x44; 32],
            effect_hash: [0x55; 32],
            shielded_sighash: [0x66; 32],
        };
        let required: Vec<_> = (0..MAX_ACTION_SIGNATURES as u32)
            .map(|action_index| SignatureLocationV2 {
                pool: ReviewPoolV2::Orchard,
                action_index,
            })
            .collect();
        let signatures = required
            .iter()
            .map(|location| ActionSignature {
                pool: PoolId::Orchard,
                action_index: location.action_index,
                signature: [location.action_index as u8; 64],
            })
            .collect();
        let response = SigningResponse::new(
            RequestId::new(binding.request_id),
            AccountCommitment::new(binding.account_commitment),
            RequestDigest::new(binding.request_digest),
            ReviewHash::new(binding.review_hash),
            signatures,
        )
        .unwrap();
        let encoded = Message::SigningResponse(response).encode().unwrap();
        assert!(encoded.len() <= native_api::MAX_RESPONSE_DISPLAY_INPUT);
        assert!(encoded.len() <= MAX_SPEND_RESPONSE_DISPLAY_INPUT);
        native_api::with_owner(|owner| {
            owner.state = SessionState::SpendResponded(SpendRespondedSession {
                handle: binding.handle.bytes,
                lifetime: qr_lifetime::QrLifetime::capture(RESPONSE_TIMEOUT).unwrap(),
                lease: Zeroizing::new(lease.bytes),
                binding: Zeroizing::new(binding),
                required,
                response_sha256: Zeroizing::new(Sha256::digest(&encoded).into()),
                render_stage: SpendRenderStage::Ready,
            });
        })
        .unwrap();

        let displayed =
            unsafe { vault_spend_render_response(lease, encoded.as_ptr(), encoded.len()) };
        assert_eq!(displayed.status, VaultNativeStatus::Ok);
        assert!(!displayed.display.data.is_null());
        assert!(displayed.display.len <= display::MAX_SPEND_DISPLAY_BYTES);
        unsafe { vault_mobile_free(displayed.display) };
        assert_eq!(vault_spend_abort(lease), VaultNativeStatus::Ok);
    }

    #[test]
    fn wrong_lease_seed_network_and_stale_handle_fail_closed() {
        let _process_owner = crate::global_c_abi_test_guard();
        let material = vault_material();
        let payload = material.protected_payload().unwrap();
        let context = vault_api::selected_material(payload.as_slice())
            .unwrap()
            .into_review_context()
            .unwrap();
        let validated =
            preflight_spend_v2(SpendPolicyV2::provisional(selected_network()), request())
                .unwrap()
                .validate(&context)
                .unwrap();
        let first_binding = binding([0x38; 32], &validated);
        let operation = NativeSpendOperation::begin(validated, observed(first_binding)).unwrap();
        assert!(
            vault_api::selected_material(payload.as_slice())
                .unwrap()
                .finish_spend(operation, &[0x99; 32])
                .is_err()
        );

        let context = vault_api::selected_material(payload.as_slice())
            .unwrap()
            .into_review_context()
            .unwrap();
        let validated =
            preflight_spend_v2(SpendPolicyV2::provisional(selected_network()), request())
                .unwrap()
                .validate(&context)
                .unwrap();
        let binding = binding([0x39; 32], &validated);
        let operation = NativeSpendOperation::begin(validated, observed(binding)).unwrap();
        let lease = *operation.lease_bytes();
        let mut other = VaultDraft::generate_for_network(NetworkId::Mainnet).unwrap();
        let other_words = other.word_indices().unwrap();
        let other_answers = Zeroizing::new(
            other
                .confirmation_positions()
                .map(|position| other_words[position as usize]),
        );
        other.check_confirmation(other_answers.as_slice()).unwrap();
        let other = other.confirm(other_answers.as_slice()).unwrap();
        assert!(other.finish_spend(operation, &lease).is_err());

        let foreign_network = match selected_network() {
            NetworkId::Testnet => NetworkId::Mainnet,
            NetworkId::Mainnet => NetworkId::Testnet,
        };
        let mut words = [0; WORD_COUNT];
        words[23] = 102;
        let draft = VaultDraft::restore_for_network(&words, foreign_network).unwrap();
        let answers = Zeroizing::new(
            draft
                .confirmation_positions()
                .map(|position| words[position as usize]),
        );
        let foreign = draft.confirm(answers.as_slice()).unwrap();
        let expected = match selected_network() {
            NetworkId::Testnet => VaultNativeStatus::InvalidInput,
            NetworkId::Mainnet => VaultNativeStatus::InvalidInput,
        };
        assert!(matches!(
            vault_api::selected_material(foreign.protected_payload().unwrap().as_slice()),
            Err(status) if status == expected
        ));

        let now = Instant::now();
        let handle = [0x44; 32];
        let mut owner = SessionOwner {
            state: SessionState::SpendScanning(SpendScanningSession {
                handle,
                opened_at: now,
                lifetime: qr_lifetime::QrLifetime::capture(SCAN_TIMEOUT).unwrap(),
                reassembler: UrReassembler::new(),
            }),
            ..SessionOwner::default()
        };
        assert!(matches!(
            owner.cancel_handle([0x45; 32], now),
            Err(StableError::InvalidHandle)
        ));
        assert!(matches!(owner.state, SessionState::SpendScanning(_)));
        assert!(owner.cancel_handle(handle, now).is_ok());
        assert!(matches!(owner.state, SessionState::Idle));
    }

    #[test]
    fn adapter_reviews_the_delivered_single_transaction_shapes() {
        let _global = crate::global_c_abi_test_guard();
        if selected_network() == NetworkId::Mainnet {
            // The frozen producer-contract corpus is explicitly testnet; the
            // native-vault tests above exercise the separately built mainnet path.
            return;
        }
        let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fixtures/producer-contract");
        let account = AccountContext::from_synthetic_seed(NetworkId::Testnet, &[0; 32]).unwrap();
        for name in [
            "maximum-no-change",
            "ordinary-zero-change",
            "ordinary-positive-change",
            "ordinary-four-change",
            "ordinary-self-payment",
            "ordinary-multi-input",
            "v5-orchard-to-transparent",
            "v6-ironwood-to-transparent",
            "v6-both-input-pools",
            "immediate-migration-17-inputs",
        ] {
            let request = vault_protocol::SigningRequest::new(
                vault_protocol::RequestId::new([0x52; 32]),
                NetworkId::Testnet,
                account.account_commitment(),
                std::fs::read(root.join(name).join("signer.pczt")).unwrap(),
            )
            .unwrap();
            let validated =
                preflight_spend_v2(SpendPolicyV2::provisional(NetworkId::Testnet), request)
                    .and_then(|preflight| preflight.validate(&account))
                    .unwrap_or_else(|error| panic!("{name}: {error}"));
            let bytes = encode_review_json(validated.review(), validated.review_hash().as_bytes())
                .unwrap_or_else(|status| panic!("{name}: JSON status {status:?}"));
            let review = strict_review_json(&bytes).unwrap();
            assert_eq!(review.schema_version, 2, "{name}");
            assert_eq!(
                review.resource_usage.required_signatures as usize,
                validated.required_signatures().len(),
                "{name}"
            );
        }
    }

    fn schema3_review() -> (SpendReviewV2, ReviewHash) {
        let material = vault_material();
        let context = material.into_review_context().unwrap();
        let request = request();
        let validated = preflight_spend_v2(SpendPolicyV2::provisional(selected_network()), request)
            .unwrap()
            .validate(&context)
            .unwrap();
        let mut review = validated.review().clone();
        review.schema_version = 3;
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
    fn round_projection_schema3_preserves_legacy_schema2_and_empty_transparent_inputs() {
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

        let legacy = encode_review_json(
            &SpendReviewV2 {
                schema_version: 2,
                ..review
            },
            hash.as_bytes(),
        )
        .unwrap();
        assert_eq!(strict_review_json(&legacy).unwrap().schema_version, 2);
        assert!(
            serde_json::from_slice::<Value>(&legacy)
                .unwrap()
                .get("transparent_inputs")
                .is_none()
        );
    }

    #[test]
    fn single_review_requires_the_rust_change_index_fact() {
        let (mut review, hash) = schema3_review();
        review.schema_version = 2;
        review.change_index_unusual = true;
        let bytes = encode_review_json(&review, hash.as_bytes()).unwrap();
        let parsed = strict_review_json(&bytes).unwrap();
        assert!(parsed.change_index_unusual);

        for mutate in [
            |value: &mut Value| {
                value
                    .as_object_mut()
                    .unwrap()
                    .remove("change_index_unusual");
            },
            |value: &mut Value| value["change_index_unusual"] = json!("true"),
            |value: &mut Value| {
                value.as_object_mut().unwrap().remove("opaque_zero_outputs");
            },
            |value: &mut Value| {
                value["opaque_zero_outputs"] = json!([{"pool": "orchard", "count": 0}]);
            },
        ] {
            let mut value: Value = serde_json::from_slice(&bytes).unwrap();
            mutate(&mut value);
            assert!(strict_review_json(&serde_json::to_vec(&value).unwrap()).is_err());
        }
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

        let member_len = |review: &SpendReviewV2, ordinal, hash: ReviewHash| {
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

    #[test]
    fn sapling_outputs_are_rejected_during_keyless_preflight() {
        let _global = crate::global_c_abi_test_guard();
        if selected_network() == NetworkId::Mainnet {
            return;
        }
        let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fixtures/producer-contract");
        let account = AccountContext::from_synthetic_seed(NetworkId::Testnet, &[0; 32]).unwrap();
        for name in ["v5-orchard-to-sapling", "v6-ironwood-to-sapling"] {
            native_api::with_owner(|owner| owner.state = SessionState::Idle).unwrap();
            let request = SigningRequest::new(
                RequestId::new([0x53; 32]),
                NetworkId::Testnet,
                account.account_commitment(),
                std::fs::read(root.join(name).join("signer.pczt")).unwrap(),
            )
            .unwrap();
            let begun = vault_spend_scan_begin();
            let mut status = VaultNativeStatus::Pending;
            for fragment in encode_ur_fragments(&Message::SigningRequest(request)).unwrap() {
                status = unsafe {
                    vault_spend_scan_frame(begun.handle, fragment.as_ptr(), fragment.len()).status
                };
            }
            assert_eq!(status, VaultNativeStatus::UnsupportedSapling, "{name}");
            assert_eq!(
                vault_spend_phase(begun.handle).status,
                VaultNativeStatus::InvalidHandle,
                "{name}"
            );
        }
    }

    #[test]
    fn genuine_sapling_spend_is_rejected_at_the_mobile_scan_boundary() {
        let _global = crate::global_c_abi_test_guard();
        if selected_network() == NetworkId::Mainnet {
            return;
        }
        native_api::with_owner(|owner| owner.state = SessionState::Idle).unwrap();
        assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Ok);
        assert_eq!(
            vault_viewing_status(),
            VaultNativeStatus::ViewingUnavailable
        );

        let material = vault_material();
        let account = material.account_export().unwrap();
        let pczt = include_bytes!("../../../fixtures/sapling-rejection/nonzero-sapling-spend.pczt");
        assert_eq!(pczt.len(), 7_774);
        assert_eq!(
            hex::encode(Sha256::digest(pczt)),
            "b0ac66a6ca1ca510ea01f1dfd970aa7b14bebbc33272055369d1103a8f3794ba"
        );
        let fixture_manifest: serde_json::Value = serde_json::from_slice(include_bytes!(
            "../../../fixtures/sapling-rejection/manifest.json"
        ))
        .unwrap();
        assert_eq!(fixture_manifest["nonzero"]["sapling_spends"], 1);
        assert_eq!(fixture_manifest["nonzero"]["sapling_outputs"], 2);
        assert_eq!(
            fixture_manifest["nonzero"]["sha256"],
            hex::encode(Sha256::digest(pczt))
        );
        let request = SigningRequest::new(
            RequestId::new([0x54; 32]),
            NetworkId::Testnet,
            account.account_commitment,
            pczt.to_vec(),
        )
        .unwrap();
        let frames = encode_ur_fragments(&Message::SigningRequest(request)).unwrap();

        let begun = vault_spend_scan_begin();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        let mut status = VaultNativeStatus::Pending;
        for frame in &frames {
            status =
                unsafe { vault_spend_scan_frame(begun.handle, frame.as_ptr(), frame.len()).status };
        }
        assert_eq!(status, VaultNativeStatus::UnsupportedSapling);
        assert_eq!(
            vault_spend_phase(begun.handle).status,
            VaultNativeStatus::InvalidHandle
        );
        assert_eq!(
            vault_spend_camera_stopped(begun.handle),
            VaultNativeStatus::InvalidHandle
        );
        assert_eq!(
            vault_custody_spend_review(begun.handle).status,
            VaultNativeStatus::InvalidHandle
        );
        let mut binding = empty_binding();
        binding.handle = begun.handle;
        assert_eq!(
            vault_spend_begin(binding).status,
            VaultNativeStatus::InvalidHandle
        );
        assert_eq!(
            vault_viewing_status(),
            VaultNativeStatus::ViewingUnavailable
        );
    }
}
