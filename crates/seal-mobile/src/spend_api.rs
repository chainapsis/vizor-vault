//! Native-only schema-2 shared-spend admission and signing adapter.

use super::*;
use seal_core::{
    native_operation::{
        BeginError, NativeContextSpendOperation, NativeSpendOperation, SpendReviewBinding,
    },
    spend_v2::{
        ActionCountV2, AddressKindV2, InputAuthorizationV2, OutputRoleV2, PoolBalanceV2,
        PreflightedContextSpendV2, PreflightedSpendV2, ReceiverKindV2, ReviewPoolV2,
        SignatureLocationV2, SpendMemoKindV2, SpendPolicyV2, SpendReviewV2, SpendScopeV2,
        ValidatedSpendV2, preflight_context_spend_v2, preflight_spend_v2,
    },
};
use seal_protocol::ReviewContextCommitment;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};

const SCAN_TIMEOUT: Duration = Duration::from_secs(120);
const REVIEW_TIMEOUT: Duration = Duration::from_secs(300);
const AUTH_TIMEOUT: Duration = Duration::from_secs(120);
const RESPONSE_TIMEOUT: Duration = Duration::from_secs(120);
const MAX_REVIEW_JSON_BYTES: usize = 128 * 1024;
const MAX_SPEND_RESPONSE_DISPLAY_INPUT: usize = seal_protocol::MAX_ENVELOPE_BYTES;

pub(super) struct SpendScanningSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) opened_at: Instant,
    reassembler: UrReassembler,
}

pub(super) struct SpendPreflightSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) opened_at: Instant,
    pub(super) request: SpendPreflightRequest,
}

pub(super) enum SpendPreflightRequest {
    Legacy(PreflightedSpendV2),
    Context(PreflightedContextSpendV2),
    LinkedTex(Box<seal_core::linked_tex::PreflightedLinkedTexRequest>),
    TransparentOperation(Box<seal_core::transparent_operation::PreflightedTransparentOperation>),
}

pub(super) struct SpendClaimSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) opened_at: Instant,
    pub(super) profile: u32,
}

pub(super) struct SpendReviewSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) opened_at: Instant,
    pub(super) viewing_generation: u64,
    request: ValidatedSpendV2,
}

pub(super) struct SpendSigningSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) opened_at: Instant,
    lease: Zeroizing<[u8; HANDLE_BYTES]>,
    binding: Zeroizing<SealSpendBinding>,
    required: Vec<SignatureLocationV2>,
    review_context_commitment: Option<ReviewContextCommitment>,
}

enum SpendNativeOperation {
    Legacy(NativeSpendOperation),
    Context(NativeContextSpendOperation),
}

impl SpendNativeOperation {
    fn lease_bytes(&self) -> &[u8; 32] {
        match self {
            Self::Legacy(operation) => operation.lease_bytes(),
            Self::Context(operation) => operation.lease_bytes(),
        }
    }

    fn matches_lease(&self, candidate: &[u8; 32]) -> bool {
        match self {
            Self::Legacy(operation) => operation.matches_lease(candidate),
            Self::Context(operation) => operation.matches_lease(candidate),
        }
    }
}

pub(super) struct SpendAuthorizingSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) opened_at: Instant,
    pub(super) viewing_generation: u64,
    operation: SpendNativeOperation,
    binding: Zeroizing<SealSpendBinding>,
    required: Vec<SignatureLocationV2>,
    review_context_commitment: Option<ReviewContextCommitment>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum SpendRenderStage {
    Ready,
    Rendering,
    Rendered,
}

pub(super) struct SpendRespondedSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) opened_at: Instant,
    lease: Zeroizing<[u8; HANDLE_BYTES]>,
    binding: Zeroizing<SealSpendBinding>,
    required: Vec<SignatureLocationV2>,
    review_context_commitment: Option<ReviewContextCommitment>,
    response_sha256: Zeroizing<[u8; 32]>,
    render_stage: SpendRenderStage,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct SealSpendBinding {
    pub handle: SealNativeToken,
    pub request_id: [u8; 32],
    pub request_digest: [u8; 32],
    pub account_commitment: [u8; 32],
    pub review_hash: [u8; 32],
    pub effect_hash: [u8; 32],
    pub shielded_sighash: [u8; 32],
}

impl Zeroize for SealSpendBinding {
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
pub struct SealSpendScanResult {
    pub status: SealNativeStatus,
    pub handle: SealNativeToken,
    pub unique_fragments: u32,
    pub expected_fragments: u32,
}

/// Stable phase/deadline snapshot for the exact active spend token.
/// Phase values are documented in `seal_mobile.h`.
#[repr(C)]
pub struct SealSpendPhaseResult {
    pub status: SealNativeStatus,
    pub phase: u32,
    pub remaining_ms: u32,
}

#[repr(C)]
pub struct SealSpendReviewResult {
    pub status: SealNativeStatus,
    pub binding: SealSpendBinding,
    pub review_json: SealMobileBuffer,
}

impl SealSpendScanResult {
    fn failure(status: SealNativeStatus) -> Self {
        Self {
            status,
            handle: SealNativeToken { bytes: [0; 32] },
            unique_fragments: 0,
            expected_fragments: 0,
        }
    }
}

impl SealSpendReviewResult {
    fn failure(status: SealNativeStatus) -> Self {
        Self {
            status,
            binding: empty_binding(),
            review_json: SealMobileBuffer::empty(),
        }
    }
}

fn empty_binding() -> SealSpendBinding {
    SealSpendBinding {
        handle: SealNativeToken { bytes: [0; 32] },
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

pub(super) fn is_expired(state: &SessionState, now: Instant) -> bool {
    let (opened_at, timeout) = match state {
        SessionState::SpendScanning(value) => (value.opened_at, SCAN_TIMEOUT),
        SessionState::SpendAwaitingCameraStop(value) | SessionState::SpendAwaitingReview(value) => {
            (value.opened_at, REVIEW_TIMEOUT)
        }
        SessionState::SpendReviewAuthenticating(value) => (value.opened_at, AUTH_TIMEOUT),
        SessionState::SpendSigning(value) => (value.opened_at, AUTH_TIMEOUT),
        SessionState::SpendReviewing(value) => (value.opened_at, REVIEW_TIMEOUT),
        SessionState::SpendAuthorizing(value) => (value.opened_at, AUTH_TIMEOUT),
        SessionState::SpendResponded(value) => (value.opened_at, RESPONSE_TIMEOUT),
        _ => return false,
    };
    now.saturating_duration_since(opened_at) >= timeout
}

pub(super) fn phase_snapshot(
    state: &SessionState,
    token: &[u8; HANDLE_BYTES],
    now: Instant,
) -> Option<(u32, u32)> {
    let (matches, phase, opened_at, timeout) = match state {
        SessionState::SpendScanning(value) => {
            (value.handle == *token, 1, value.opened_at, SCAN_TIMEOUT)
        }
        SessionState::SpendAwaitingCameraStop(value) => {
            (value.handle == *token, 2, value.opened_at, REVIEW_TIMEOUT)
        }
        SessionState::SpendAwaitingReview(value) => {
            (value.handle == *token, 3, value.opened_at, REVIEW_TIMEOUT)
        }
        SessionState::SpendReviewAuthenticating(value) => {
            (value.handle == *token, 4, value.opened_at, AUTH_TIMEOUT)
        }
        SessionState::SpendReviewing(value) => {
            (value.handle == *token, 5, value.opened_at, REVIEW_TIMEOUT)
        }
        SessionState::SpendAuthorizing(value) => (
            value.operation.matches_lease(token),
            6,
            value.opened_at,
            AUTH_TIMEOUT,
        ),
        SessionState::SpendSigning(value) => {
            (&*value.lease == token, 7, value.opened_at, AUTH_TIMEOUT)
        }
        SessionState::SpendResponded(value) => {
            (&*value.lease == token, 8, value.opened_at, RESPONSE_TIMEOUT)
        }
        _ => return native_api::linked_tex_phase_snapshot(state, token, now),
    };
    if !matches {
        return None;
    }
    let remaining = timeout.saturating_sub(now.saturating_duration_since(opened_at));
    Some((
        phase,
        u32::try_from(remaining.as_millis()).unwrap_or(u32::MAX),
    ))
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_spend_phase(token: SealNativeToken) -> SealSpendPhaseResult {
    catch_unwind(AssertUnwindSafe(|| {
        native_api::with_owner(|owner| {
            let now = Instant::now();
            if owner.is_expired(now) {
                owner.state = SessionState::Idle;
                return SealSpendPhaseResult {
                    status: SealNativeStatus::Expired,
                    phase: 0,
                    remaining_ms: 0,
                };
            }
            match phase_snapshot(&owner.state, &token.bytes, now) {
                Some((phase, remaining_ms)) => SealSpendPhaseResult {
                    status: SealNativeStatus::Ok,
                    phase,
                    remaining_ms,
                },
                None => SealSpendPhaseResult {
                    status: SealNativeStatus::InvalidHandle,
                    phase: 0,
                    remaining_ms: 0,
                },
            }
        })
        .unwrap_or(SealSpendPhaseResult {
            status: SealNativeStatus::Internal,
            phase: 0,
            remaining_ms: 0,
        })
    }))
    .unwrap_or(SealSpendPhaseResult {
        status: SealNativeStatus::Internal,
        phase: 0,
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

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
enum JsonNetwork {
    Mainnet,
    Testnet,
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
enum JsonPool {
    Transparent,
    Sapling,
    Orchard,
    Ironwood,
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
enum JsonAuthorization {
    Required,
    PreauthorizedDummy,
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
enum JsonOutputRole {
    ExternalPayment,
    OwnedExternalPayment,
    OwnedInternal,
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
enum JsonAddressKind {
    Unified,
    Sapling,
    Transparent,
    Tex,
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
enum JsonReceiverKind {
    Transparent,
    Sapling,
    Orchard,
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
enum JsonMemoKind {
    None,
    Empty,
    Text,
    Arbitrary,
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
enum JsonScopeKind {
    Single,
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
    pool_balances: Vec<JsonPoolBalance>,
    fee_zat: u64,
    conventional_fee_zat: u64,
    fee_overpay_zat: u64,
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

fn strict_review_json(bytes: &[u8]) -> Result<StrictReviewJson, ()> {
    let value: StrictReviewJson = serde_json::from_slice(bytes).map_err(|_| ())?;
    let network_matches = matches!(
        (SIGNER_NETWORK, value.network),
        (NetworkId::Mainnet, JsonNetwork::Mainnet) | (NetworkId::Testnet, JsonNetwork::Testnet)
    );
    let action_total = value.action_counts.iter().try_fold(0u32, |total, item| {
        let _ = item.pool;
        total.checked_add(item.actions)
    });
    let fee_matches = value
        .conventional_fee_zat
        .checked_add(value.fee_overpay_zat)
        == Some(value.fee_zat);
    let resources_match = action_total == Some(value.resource_usage.total_actions)
        && usize::try_from(value.resource_usage.required_signatures).ok()
            == Some(value.required_signatures.len())
        && value.resource_usage.signer_pczt_bytes > 0
        && value.resource_usage.review_cbor_bytes > 0;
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
        })
        || value.outputs.iter().any(|output| {
            output.address.is_empty()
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
) -> Result<Vec<u8>, SealNativeStatus> {
    let scope = match &review.scope {
        SpendScopeV2::Single => json!({"kind": "single"}),
        SpendScopeV2::Dependent(_) => return Err(SealNativeStatus::Unavailable),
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
        "network": match review.network { seal_core::ReviewNetwork::Mainnet => "mainnet", seal_core::ReviewNetwork::Testnet => "testnet" },
        "account_commitment": hex::encode(review.account_commitment),
        "transaction_version": review.transaction_version,
        "consensus_branch_id": review.consensus_branch_id,
        "expiry_height": review.expiry_height,
        "scope": scope,
        "effect_hash": hex::encode(review.effect_hash),
        "shielded_sighash": hex::encode(review.shielded_sighash),
        "inputs": inputs,
        "outputs": outputs,
        "pool_balances": review.pool_balances.iter().map(balance_json).collect::<Vec<_>>(),
        "fee_zat": review.fee_zat,
        "conventional_fee_zat": review.conventional_fee_zat,
        "fee_overpay_zat": review.fee_overpay_zat,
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
    let bytes = serde_json::to_vec(&value).map_err(|_| SealNativeStatus::Internal)?;
    if bytes.is_empty() || bytes.len() > MAX_REVIEW_JSON_BYTES || bytes.len() > MAX_OUTPUT_BYTES {
        return Err(SealNativeStatus::ResponseLimit);
    }
    strict_review_json(&bytes).map_err(|_| SealNativeStatus::Internal)?;
    Ok(bytes)
}

fn binding(handle: [u8; 32], request: &ValidatedSpendV2) -> SealSpendBinding {
    SealSpendBinding {
        handle: SealNativeToken { bytes: handle },
        request_id: *request.request_id().as_bytes(),
        request_digest: *request.request_digest().as_bytes(),
        account_commitment: request.review().account_commitment,
        review_hash: *request.review_hash().as_bytes(),
        effect_hash: *request.effect_hash(),
        shielded_sighash: *request.shielded_sighash(),
    }
}

fn observed(value: SealSpendBinding) -> SpendReviewBinding {
    SpendReviewBinding::from_bytes(
        value.request_id,
        value.request_digest,
        value.review_hash,
        value.effect_hash,
        value.shielded_sighash,
    )
}

fn map_begin(error: BeginError) -> SealNativeStatus {
    match error {
        BeginError::BindingMismatch => SealNativeStatus::BindingMismatch,
        BeginError::EntropyUnavailable => SealNativeStatus::Unavailable,
    }
}

fn clear_exact_claim(owner: &mut SessionOwner, handle: [u8; 32]) {
    if matches!(active_handle(&owner.state), Some(current) if current == handle) {
        owner.state = SessionState::Idle;
    }
}

fn abort_authorizing_lease(owner: &mut SessionOwner, lease: SealNativeToken) -> SealNativeStatus {
    let matches = matches!(
        &owner.state,
        SessionState::SpendAuthorizing(value) if value.operation.matches_lease(&lease.bytes)
    );
    if matches {
        owner.state = SessionState::Idle;
        SealNativeStatus::Ok
    } else {
        SealNativeStatus::InvalidLease
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_spend_scan_begin() -> SealSpendScanResult {
    let result = catch_unwind(AssertUnwindSafe(|| {
        native_api::with_owner(|owner| {
            owner.clear_expired(Instant::now());
            if !matches!(owner.state, SessionState::Idle) || vault_api::has_draft(Instant::now()) {
                return Err(SealNativeStatus::Pending);
            }
            let handle = random_handle().map_err(|_| SealNativeStatus::Unavailable)?;
            owner.state = SessionState::SpendScanning(SpendScanningSession {
                handle,
                opened_at: Instant::now(),
                reassembler: UrReassembler::new(),
            });
            Ok(handle)
        })?
    }))
    .unwrap_or(Err(SealNativeStatus::Internal));
    match result {
        Ok(handle) => SealSpendScanResult {
            status: SealNativeStatus::Ok,
            handle: SealNativeToken { bytes: handle },
            unique_fragments: 0,
            expected_fragments: 0,
        },
        Err(status) => SealSpendScanResult::failure(status),
    }
}

fn scan_transport_failure(error: seal_protocol::Error) -> SealNativeStatus {
    use seal_protocol::Error as E;
    match error {
        E::PcztTooLarge(_)
        | E::EnvelopeTooLarge(_)
        | E::AccountPairingEnvelopeTooLarge(_)
        | E::IndependentBatchPcztBytes(_)
        | E::LinkedTexPcztBytes(_)
        | E::UrFragmentTooLarge(_)
        | E::UniqueFragmentLimit
        | E::IngestAttemptLimit
        | E::CumulativeByteLimit => SealNativeStatus::ResourceLimit,
        E::FragmentDataLimit(value) if value > seal_protocol::MAX_FRAGMENT_DATA_BYTES => {
            SealNativeStatus::ResourceLimit
        }
        E::FragmentCountLimit(value) if value > seal_protocol::MAX_FRAGMENT_COUNT => {
            SealNativeStatus::ResourceLimit
        }
        E::SequenceNumberLimit(value) if value > seal_protocol::MAX_SEQUENCE_NUMBER => {
            SealNativeStatus::ResourceLimit
        }
        E::ClaimedMessageLength(value) if value as usize > seal_protocol::MAX_UR_PAYLOAD_BYTES => {
            SealNativeStatus::ResourceLimit
        }
        E::SessionTimedOut => SealNativeStatus::Expired,
        _ => SealNativeStatus::InvalidInput,
    }
}

pub(super) fn transparent_operation_resource_failure(
    error: &seal_core::transparent_operation::OperationError,
) -> Option<SealNativeStatus> {
    use seal_core::{spend_v2::SpendError as S, transparent_operation::OperationError as O};
    match error {
        O::Validation(
            S::ResourceBytes(_)
            | S::ResourceCollections
            | S::ResourceActions
            | S::ResourceSignatures
            | S::ResourceReviewItems
            | S::ResourceReviewBytes,
        ) => Some(SealNativeStatus::ResourceLimit),
        _ => None,
    }
}

fn scan_preflight_failure(error: seal_core::spend_v2::SpendError) -> SealNativeStatus {
    use seal_core::spend_v2::SpendError as E;
    match error {
        E::ResourceBytes(_)
        | E::ResourceCollections
        | E::ResourceActions
        | E::ResourceSignatures
        | E::ResourceReviewItems
        | E::ResourceReviewBytes => SealNativeStatus::ResourceLimit,
        _ => SealNativeStatus::InvalidInput,
    }
}

/// # Safety
/// For a nonzero in-range length, `fragment` must remain readable for `len`
/// bytes during this call. An out-of-range length is never read and may use
/// a null pointer, so native adapters can reject it without copying input.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_spend_scan_frame(
    handle: SealNativeToken,
    fragment: *const u8,
    len: usize,
) -> SealSpendScanResult {
    let result = catch_unwind(AssertUnwindSafe(|| {
        native_api::with_owner(|owner| {
            let now = Instant::now();
            if is_expired(&owner.state, now) {
                owner.state = SessionState::Idle;
                return Err(SealNativeStatus::Expired);
            }
            let SessionState::SpendScanning(session) = &owner.state else {
                return Err(SealNativeStatus::InvalidHandle);
            };
            if session.handle != handle.bytes {
                return Err(SealNativeStatus::InvalidHandle);
            }
            let SessionState::SpendScanning(mut session) =
                std::mem::replace(&mut owner.state, SessionState::Idle)
            else {
                unreachable!()
            };
            if len > seal_protocol::MAX_UR_FRAGMENT_BYTES {
                return Err(SealNativeStatus::ResourceLimit);
            }
            if fragment.is_null() || len == 0 {
                return Err(SealNativeStatus::InvalidInput);
            }
            let fragment =
                std::str::from_utf8(unsafe { std::slice::from_raw_parts(fragment, len) })
                    .map_err(|_| SealNativeStatus::InvalidInput)?;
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
                        SealNativeStatus::Pending,
                        unique_fragments as u32,
                        expected_fragments,
                    ))
                }
                Ok(ReceiveStatus::Complete(Message::SigningRequest(request))) => {
                    let request =
                        preflight_spend_v2(SpendPolicyV2::provisional(SIGNER_NETWORK), request)
                            .map_err(scan_preflight_failure)?;
                    owner.state = SessionState::SpendAwaitingCameraStop(SpendPreflightSession {
                        handle: handle.bytes,
                        opened_at: now,
                        request: SpendPreflightRequest::Legacy(request),
                    });
                    Ok((SealNativeStatus::Ok, 0, 0))
                }
                Ok(ReceiveStatus::Complete(Message::ContextSigningRequest(request))) => {
                    let request = preflight_context_spend_v2(
                        SpendPolicyV2::provisional(SIGNER_NETWORK),
                        request,
                    )
                    .map_err(scan_preflight_failure)?;
                    owner.state = SessionState::SpendAwaitingCameraStop(SpendPreflightSession {
                        handle: handle.bytes,
                        opened_at: now,
                        request: SpendPreflightRequest::Context(request),
                    });
                    Ok((SealNativeStatus::Ok, 0, 0))
                }
                Ok(ReceiveStatus::Complete(Message::LinkedTexRequest(request))) => {
                    let request = seal_core::linked_tex::preflight_linked_tex_request(
                        Policy::nu6_3(SIGNER_NETWORK),
                        *request,
                    )
                    .map_err(|_| SealNativeStatus::InvalidInput)?;
                    owner.state = SessionState::SpendAwaitingCameraStop(SpendPreflightSession {
                        handle: handle.bytes,
                        opened_at: now,
                        request: SpendPreflightRequest::LinkedTex(Box::new(request)),
                    });
                    Ok((SealNativeStatus::Ok, 0, 0))
                }
                Ok(ReceiveStatus::Complete(Message::TransparentOperationRequest(request))) => {
                    let request =
                        seal_core::transparent_operation::preflight_transparent_operation(
                            SpendPolicyV2::provisional(SIGNER_NETWORK),
                            *request,
                        )
                        .map_err(|error| {
                            transparent_operation_resource_failure(&error)
                                .unwrap_or(SealNativeStatus::InvalidInput)
                        })?;
                    owner.state = SessionState::SpendAwaitingCameraStop(SpendPreflightSession {
                        handle: handle.bytes,
                        opened_at: now,
                        request: SpendPreflightRequest::TransparentOperation(Box::new(request)),
                    });
                    Ok((SealNativeStatus::Ok, 0, 0))
                }
                Ok(ReceiveStatus::Complete(_)) => Err(SealNativeStatus::InvalidInput),
                Err(error) => Err(scan_transport_failure(error)),
            }
        })?
    }))
    .unwrap_or(Err(SealNativeStatus::Internal));
    match result {
        Ok((status, unique_fragments, expected_fragments)) => SealSpendScanResult {
            status,
            handle,
            unique_fragments,
            expected_fragments,
        },
        Err(status) => SealSpendScanResult::failure(status),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_spend_camera_stopped(handle: SealNativeToken) -> SealNativeStatus {
    catch_unwind(AssertUnwindSafe(|| {
        native_api::with_owner(|owner| {
            let now = Instant::now();
            if is_expired(&owner.state, now) {
                owner.state = SessionState::Idle;
                return SealNativeStatus::Expired;
            }
            let SessionState::SpendAwaitingCameraStop(value) = &owner.state else {
                return SealNativeStatus::InvalidHandle;
            };
            if value.handle != handle.bytes {
                return SealNativeStatus::InvalidHandle;
            }
            let SessionState::SpendAwaitingCameraStop(mut value) =
                std::mem::replace(&mut owner.state, SessionState::Idle)
            else {
                unreachable!()
            };
            value.opened_at = now;
            owner.state = SessionState::SpendAwaitingReview(value);
            SealNativeStatus::Ok
        })
        .unwrap_or(SealNativeStatus::Internal)
    }))
    .unwrap_or(SealNativeStatus::Internal)
}

fn validate_review(
    handle: SealNativeToken,
) -> Result<(SealSpendBinding, Vec<u8>), SealNativeStatus> {
    let request = native_api::with_owner(|owner| {
        let now = Instant::now();
        if is_expired(&owner.state, now) {
            owner.state = SessionState::Idle;
            return Err(SealNativeStatus::Expired);
        }
        let SessionState::SpendAwaitingReview(value) = &owner.state else {
            return Err(SealNativeStatus::InvalidHandle);
        };
        if value.handle != handle.bytes {
            return Err(SealNativeStatus::InvalidHandle);
        }
        if matches!(
            value.request,
            SpendPreflightRequest::LinkedTex(_) | SpendPreflightRequest::TransparentOperation(_)
        ) {
            return Err(SealNativeStatus::BindingMismatch);
        }
        let SessionState::SpendAwaitingReview(value) = std::mem::replace(
            &mut owner.state,
            SessionState::SpendReviewAuthenticating(SpendClaimSession {
                handle: handle.bytes,
                opened_at: now,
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
            let commitment = request.account_commitment();
            let account = if commitment == snapshot.identity.paired_account().account_commitment() {
                snapshot.identity.paired_account()
            } else if commitment == snapshot.identity.legacy_account().account_commitment() {
                snapshot.identity.legacy_account()
            } else {
                let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle.bytes));
                return Err(SealNativeStatus::SigningFailed);
            };
            request
                .validate(account)
                .map_err(|_| SealNativeStatus::SigningFailed)
        }
        SpendPreflightRequest::Context(request) => request
            .validate(snapshot.identity.paired_account())
            .map_err(|_| SealNativeStatus::SigningFailed),
        SpendPreflightRequest::LinkedTex(_) => Err(SealNativeStatus::BindingMismatch),
        SpendPreflightRequest::TransparentOperation(_) => Err(SealNativeStatus::BindingMismatch),
    };
    let validated = match result {
        Ok(value) => value,
        Err(status) => {
            let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle.bytes));
            return Err(status);
        }
    };
    let binding = binding(handle.bytes, &validated);
    let review_json = match encode_review_json(validated.review(), &binding.review_hash) {
        Ok(value) => value,
        Err(status) => {
            let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle.bytes));
            return Err(status);
        }
    };
    viewing_api::with_publication_fence(snapshot.generation, |owner, current| {
        if !current {
            clear_exact_claim(owner, handle.bytes);
            return Err(SealNativeStatus::ViewingStale);
        }
        let now = Instant::now();
        if is_expired(&owner.state, now) {
            owner.state = SessionState::Idle;
            return Err(SealNativeStatus::Expired);
        }
        let SessionState::SpendReviewAuthenticating(claim) = &owner.state else {
            return Err(SealNativeStatus::InvalidHandle);
        };
        if claim.handle != handle.bytes {
            return Err(SealNativeStatus::InvalidHandle);
        }
        owner.state = SessionState::SpendReviewing(Box::new(SpendReviewSession {
            handle: handle.bytes,
            opened_at: now,
            viewing_generation: snapshot.generation,
            request: validated,
        }));
        Ok(())
    })??;
    Ok((binding, review_json))
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_vault_spend_review(handle: SealNativeToken) -> SealSpendReviewResult {
    let result = catch_unwind(AssertUnwindSafe(|| validate_review(handle))).unwrap_or_else(|_| {
        let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle.bytes));
        Err(SealNativeStatus::Internal)
    });
    match result {
        Ok((binding, review_json)) => SealSpendReviewResult {
            status: SealNativeStatus::Ok,
            binding,
            review_json: into_buffer(review_json),
        },
        Err(status) => SealSpendReviewResult::failure(status),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_spend_begin(binding: SealSpendBinding) -> SealNativeLeaseResult {
    let result = catch_unwind(AssertUnwindSafe(|| {
        let generation = native_api::with_owner(|owner| match &owner.state {
            SessionState::SpendReviewing(value) if value.handle == binding.handle.bytes => {
                Ok(value.viewing_generation)
            }
            _ => Err(SealNativeStatus::InvalidHandle),
        })??;
        viewing_api::with_publication_fence(generation, |owner, current| {
            if !current {
                if matches!(&owner.state, SessionState::SpendReviewing(value)
                    if value.handle == binding.handle.bytes)
                {
                    owner.state = SessionState::Idle;
                }
                return Err(SealNativeStatus::ViewingStale);
            }
            let now = Instant::now();
            if is_expired(&owner.state, now) {
                owner.state = SessionState::Idle;
                return Err(SealNativeStatus::Expired);
            }
            let SessionState::SpendReviewing(value) = &owner.state else {
                return Err(SealNativeStatus::InvalidHandle);
            };
            if value.handle != binding.handle.bytes {
                return Err(SealNativeStatus::InvalidHandle);
            }
            if value.request.review().account_commitment != binding.account_commitment {
                return Err(SealNativeStatus::BindingMismatch);
            }
            let SessionState::SpendReviewing(value) =
                std::mem::replace(&mut owner.state, SessionState::Idle)
            else {
                unreachable!()
            };
            let value = *value;
            let required = value.request.required_signatures().to_vec();
            let review_context_commitment = value.request.review_context_commitment();
            let operation = if review_context_commitment.is_some() {
                SpendNativeOperation::Context(
                    NativeContextSpendOperation::begin(value.request, observed(binding))
                        .map_err(map_begin)?,
                )
            } else {
                SpendNativeOperation::Legacy(
                    NativeSpendOperation::begin(value.request, observed(binding))
                        .map_err(map_begin)?,
                )
            };
            let lease = *operation.lease_bytes();
            owner.state = SessionState::SpendAuthorizing(Box::new(SpendAuthorizingSession {
                handle: binding.handle.bytes,
                opened_at: now,
                viewing_generation: generation,
                operation,
                binding: Zeroizing::new(binding),
                required,
                review_context_commitment,
            }));
            Ok(SealNativeToken { bytes: lease })
        })?
    }))
    .unwrap_or(Err(SealNativeStatus::Internal));
    match result {
        Ok(lease) => SealNativeLeaseResult {
            status: SealNativeStatus::Ok,
            lease,
        },
        Err(status) => SealNativeLeaseResult::failure(status),
    }
}

fn finish_spend(
    lease: SealNativeToken,
    payload: &[u8],
) -> Result<Zeroizing<Vec<u8>>, SealNativeStatus> {
    let generation = native_api::with_owner(|owner| match &owner.state {
        SessionState::SpendAuthorizing(value) if value.operation.matches_lease(&lease.bytes) => {
            Ok(value.viewing_generation)
        }
        _ => Err(SealNativeStatus::InvalidLease),
    })??;
    let (authorization, operation) =
        viewing_api::take_selected_authorization(generation, |owner| {
            let now = Instant::now();
            if is_expired(&owner.state, now) {
                owner.state = SessionState::Idle;
                return Err(SealNativeStatus::Expired);
            }
            let SessionState::SpendAuthorizing(value) = &owner.state else {
                return Err(SealNativeStatus::InvalidLease);
            };
            if !value.operation.matches_lease(&lease.bytes) {
                return Err(SealNativeStatus::InvalidLease);
            }
            let SessionState::SpendAuthorizing(value) =
                std::mem::replace(&mut owner.state, SessionState::Idle)
            else {
                unreachable!()
            };
            let value = *value;
            let handle = value.handle;
            owner.state = SessionState::SpendSigning(SpendSigningSession {
                handle,
                opened_at: now,
                lease: Zeroizing::new(lease.bytes),
                binding: value.binding,
                required: value.required,
                review_context_commitment: value.review_context_commitment,
            });
            Ok((handle, value.operation))
        })?;
    let (handle, operation) = operation?;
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
            return Err(SealNativeStatus::SigningFailed);
        }
    };
    if !authorization.matches_identity(&fresh_identity) {
        drop(material);
        let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle));
        return Err(SealNativeStatus::BindingMismatch);
    }
    if !viewing_api::selected_authorization_is_current(&authorization)? {
        drop(material);
        let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle));
        return Err(SealNativeStatus::ViewingStale);
    }
    let response = match (operation, authorization.passphrase()) {
        (SpendNativeOperation::Legacy(operation), Some(passphrase)) => material
            .finish_spend_with_passphrase(operation, &lease.bytes, passphrase)
            .map(Message::SigningResponse),
        (SpendNativeOperation::Context(operation), Some(passphrase)) => material
            .finish_context_spend_with_passphrase(operation, &lease.bytes, passphrase)
            .map(Message::ContextSigningResponse),
        (SpendNativeOperation::Legacy(operation), None) => material
            .finish_spend(operation, &lease.bytes)
            .map(Message::SigningResponse),
        (SpendNativeOperation::Context(operation), None) => material
            .finish_context_spend(operation, &lease.bytes)
            .map(Message::ContextSigningResponse),
    }
    .map_err(|_| SealNativeStatus::SigningFailed);
    drop(material);
    let encoded = response.and_then(|message| {
        message
            .encode()
            .map(Zeroizing::new)
            .map_err(|_| SealNativeStatus::ResponseLimit)
    });
    let response = match encoded {
        Ok(value) if !value.is_empty() && value.len() <= MAX_OUTPUT_BYTES => value,
        Ok(_) => {
            let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle));
            return Err(SealNativeStatus::ResponseLimit);
        }
        Err(status) => {
            let _ = native_api::with_owner(|owner| clear_exact_claim(owner, handle));
            return Err(status);
        }
    };
    viewing_api::publish_selected_authorization(&authorization, |owner, current| {
        if !current {
            clear_exact_claim(owner, handle);
            return Err(SealNativeStatus::ViewingStale);
        }
        let now = Instant::now();
        if is_expired(&owner.state, now) {
            owner.state = SessionState::Idle;
            return Err(SealNativeStatus::Expired);
        }
        let SessionState::SpendSigning(claim) = &owner.state else {
            return Err(SealNativeStatus::InvalidLease);
        };
        if claim.handle != handle || *claim.lease != lease.bytes {
            return Err(SealNativeStatus::InvalidLease);
        }
        let SessionState::SpendSigning(claim) =
            std::mem::replace(&mut owner.state, SessionState::Idle)
        else {
            unreachable!()
        };
        owner.state = SessionState::SpendResponded(SpendRespondedSession {
            handle,
            opened_at: now,
            lease: Zeroizing::new(lease.bytes),
            binding: claim.binding,
            required: claim.required,
            review_context_commitment: claim.review_context_commitment,
            response_sha256: Zeroizing::new(Sha256::digest(response.as_slice()).into()),
            render_stage: SpendRenderStage::Ready,
        });
        Ok(())
    })??;
    Ok(response)
}

/// # Safety
/// `payload` must be the borrowed 80-byte protected record and is cleared by
/// the native caller after return.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_vault_spend_finish(
    lease: SealNativeToken,
    payload: *const u8,
    len: usize,
) -> SealNativeFinishResult {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if payload.is_null() || len != seal_core::native_vault::PAYLOAD_BYTES {
            return Err(SealNativeStatus::InvalidInput);
        }
        finish_spend(lease, unsafe { std::slice::from_raw_parts(payload, len) })
    }))
    .unwrap_or_else(|_| {
        let _ = native_api::with_owner(|owner| {
            if abort_authorizing_lease(owner, lease) != SealNativeStatus::Ok
                && matches!(&owner.state, SessionState::SpendSigning(value) if *value.lease == lease.bytes)
            {
                owner.state = SessionState::Idle;
            }
        });
        Err(SealNativeStatus::Internal)
    });
    match result {
        Ok(mut response) => SealNativeFinishResult {
            status: SealNativeStatus::Ok,
            response: into_buffer(std::mem::take(&mut *response)),
        },
        Err(status) => SealNativeFinishResult::failure(status),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_spend_status(lease: SealNativeToken) -> SealNativeStatus {
    catch_unwind(AssertUnwindSafe(|| {
        native_api::with_owner(|owner| {
            let now = Instant::now();
            if is_expired(&owner.state, now) {
                owner.state = SessionState::Idle;
                return SealNativeStatus::Expired;
            }
            match &owner.state {
                SessionState::SpendAuthorizing(value)
                    if value.operation.matches_lease(&lease.bytes) =>
                {
                    SealNativeStatus::Ok
                }
                SessionState::SpendSigning(value) if *value.lease == lease.bytes => {
                    SealNativeStatus::Pending
                }
                SessionState::SpendResponded(value) if *value.lease == lease.bytes => {
                    SealNativeStatus::Ok
                }
                _ => SealNativeStatus::InvalidLease,
            }
        })
        .unwrap_or(SealNativeStatus::Internal)
    }))
    .unwrap_or(SealNativeStatus::Internal)
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_spend_abort(lease: SealNativeToken) -> SealNativeStatus {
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
                SealNativeStatus::Ok
            } else {
                SealNativeStatus::InvalidLease
            }
        })
        .unwrap_or(SealNativeStatus::Internal)
    }))
    .unwrap_or(SealNativeStatus::Internal)
}

/// Converts the exact completed schema-2 response into bounded QR display JSON
/// once. It has no key access and cannot restart signing.
///
/// # Safety
/// `input` must remain readable for `len` bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_spend_render_response(
    lease: SealNativeToken,
    input: *const u8,
    len: usize,
) -> SealNativeDisplayResult {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len == 0 || len > MAX_SPEND_RESPONSE_DISPLAY_INPUT {
            return Err(SealNativeStatus::InvalidInput);
        }
        let response = Zeroizing::new(unsafe { std::slice::from_raw_parts(input, len) }.to_vec());
        let fingerprint: [u8; 32] = Sha256::digest(response.as_slice()).into();
        let (binding, required, review_context_commitment) = native_api::with_owner(|owner| {
            let now = Instant::now();
            if is_expired(&owner.state, now) {
                owner.state = SessionState::Idle;
                return Err(SealNativeStatus::Expired);
            }
            let SessionState::SpendResponded(value) = &mut owner.state else {
                return Err(SealNativeStatus::InvalidLease);
            };
            if *value.lease != lease.bytes {
                return Err(SealNativeStatus::InvalidLease);
            }
            if *value.response_sha256 != fingerprint {
                return Err(SealNativeStatus::BindingMismatch);
            }
            if value.render_stage != SpendRenderStage::Ready {
                return Err(if value.render_stage == SpendRenderStage::Rendering {
                    SealNativeStatus::Pending
                } else {
                    SealNativeStatus::InvalidLease
                });
            }
            value.render_stage = SpendRenderStage::Rendering;
            Ok((
                *value.binding,
                value.required.clone(),
                value.review_context_commitment,
            ))
        })??;
        let output = display::spend_response_display(
            &response,
            &binding,
            &required,
            review_context_commitment,
        )
        .map_err(|_| SealNativeStatus::ResponseLimit);
        match output {
            Ok(output)
                if !output.is_empty() && output.len() <= display::MAX_SPEND_DISPLAY_BYTES =>
            {
                native_api::with_owner(|owner| {
                    let now = Instant::now();
                    if is_expired(&owner.state, now) {
                        owner.state = SessionState::Idle;
                        return Err(SealNativeStatus::Expired);
                    }
                    let SessionState::SpendResponded(value) = &mut owner.state else {
                        return Err(SealNativeStatus::InvalidLease);
                    };
                    if *value.lease != lease.bytes
                        || value.render_stage != SpendRenderStage::Rendering
                    {
                        return Err(SealNativeStatus::InvalidLease);
                    }
                    value.render_stage = SpendRenderStage::Rendered;
                    Ok(())
                })??;
                Ok(output)
            }
            Ok(_) => {
                let _ = native_api::with_owner(|owner| {
                    if matches!(&owner.state, SessionState::SpendResponded(value) if *value.lease == lease.bytes) {
                        owner.state = SessionState::Idle;
                    }
                });
                Err(SealNativeStatus::ResponseLimit)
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
        Err(SealNativeStatus::Internal)
    });
    match result {
        Ok(display) => SealNativeDisplayResult {
            status: SealNativeStatus::Ok,
            display: into_buffer(display),
        },
        Err(status) => SealNativeDisplayResult {
            status,
            display: SealMobileBuffer::empty(),
        },
    }
}

#[cfg(test)]
mod actual_producer_tests;

#[cfg(test)]
mod tests {
    use super::*;
    use seal_core::native_vault::{VaultDraft, WORD_COUNT};
    use seal_protocol::{
        AccountCommitment, ActionSignature, ContextSigningRequest, ContextSigningResponse,
        MAX_ACTION_SIGNATURES, Message, PoolId, RequestDigest, RequestId, ReviewHash,
        SigningRequest, SigningResponse, encode_ur_fragments,
    };

    fn vault_material() -> seal_core::native_vault::VaultMaterial {
        let mut words = [0; WORD_COUNT];
        words[23] = 102;
        let draft = VaultDraft::restore_for_network(&words, SIGNER_NETWORK).unwrap();
        let answers = Zeroizing::new(
            draft
                .confirmation_positions()
                .map(|position| words[position as usize]),
        );
        draft.confirm(answers.as_slice()).unwrap()
    }

    fn other_vault_payload() -> Zeroizing<Vec<u8>> {
        let draft = VaultDraft::generate_for_network(SIGNER_NETWORK).unwrap();
        let words = draft.word_indices().unwrap();
        let answers = Zeroizing::new(
            draft
                .confirmation_positions()
                .map(|position| words[position as usize]),
        );
        Zeroizing::new(
            draft
                .confirm(answers.as_slice())
                .unwrap()
                .protected_payload()
                .unwrap()
                .to_vec(),
        )
    }

    fn request() -> seal_protocol::SigningRequest {
        let bytes = match SIGNER_NETWORK {
            NetworkId::Testnet => {
                include_bytes!("../../../fixtures/native-vault/request.cbor").as_slice()
            }
            NetworkId::Mainnet => crate::tests::selected_vault_wires().1.as_slice(),
        };
        let Message::SigningRequest(request) = Message::decode(bytes).unwrap() else {
            panic!("kind-2 request")
        };
        request
    }

    fn paired_request() -> seal_protocol::SigningRequest {
        let request = request();
        let paired = vault_material().paired_account_export().unwrap();
        SigningRequest::new(
            request.request_id,
            request.network,
            paired.account_commitment,
            request.into_pczt(),
        )
        .unwrap()
    }

    fn scan_and_review_request(request: SigningRequest) -> SealSpendReviewResult {
        let begun = seal_spend_scan_begin();
        let mut scanned = SealNativeStatus::Pending;
        for fragment in encode_ur_fragments(&Message::SigningRequest(request)).unwrap() {
            scanned = unsafe {
                seal_spend_scan_frame(begun.handle, fragment.as_ptr(), fragment.len()).status
            };
        }
        assert_eq!(scanned, SealNativeStatus::Ok);
        assert_eq!(
            seal_spend_camera_stopped(begun.handle),
            SealNativeStatus::Ok
        );
        let reviewed = seal_vault_spend_review(begun.handle);
        assert_eq!(reviewed.status, SealNativeStatus::Ok);
        reviewed
    }

    fn scan_and_review_with_installed_viewing(payload: &[u8]) -> SealSpendReviewResult {
        crate::install_viewing_for_test(payload);
        scan_and_review_request(request())
    }

    fn open_hidden_context(payload: &[u8], first: &[u8], confirmation: &[u8]) -> SealNativeToken {
        let begun = crate::seal_passphrase_context_begin();
        assert_eq!(begun.status, SealNativeStatus::Ok);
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
                crate::seal_passphrase_context_submit(
                    begun.context,
                    first_ptr,
                    first.len(),
                    confirmation_ptr,
                    confirmation.len(),
                )
            },
            SealNativeStatus::Ok
        );
        assert_eq!(
            unsafe {
                crate::seal_vault_passphrase_context_prepare(
                    begun.context,
                    payload.as_ptr(),
                    payload.len(),
                )
            },
            SealNativeStatus::Ok
        );
        assert_eq!(
            crate::seal_passphrase_context_commit(begun.context),
            SealNativeStatus::Ok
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
        let approved = seal_spend_begin(reviewed.binding);
        assert_eq!(approved.status, SealNativeStatus::Ok);
        unsafe { seal_mobile_free(reviewed.review_json) };
        let finished =
            unsafe { seal_vault_spend_finish(approved.lease, payload.as_ptr(), payload.len()) };
        assert_eq!(finished.status, SealNativeStatus::Ok);
        unsafe { seal_mobile_free(finished.response) };

        let close = crate::seal_passphrase_context_close_begin();
        assert_eq!(close.status, SealNativeStatus::Ok);
        assert_eq!(close.close.bytes, hidden.bytes);
        assert_eq!(
            crate::seal_passphrase_context_close_commit(close.close),
            SealNativeStatus::Ok
        );

        let reviewed = scan_and_review_with_installed_viewing(payload.as_slice());
        let approved = seal_spend_begin(reviewed.binding);
        assert_eq!(approved.status, SealNativeStatus::Ok);
        unsafe { seal_mobile_free(reviewed.review_json) };
        let finished =
            unsafe { seal_vault_spend_finish(approved.lease, payload.as_ptr(), payload.len()) };
        assert_eq!(finished.status, SealNativeStatus::Ok);
        unsafe { seal_mobile_free(finished.response) };
    }

    #[test]
    fn nfkd_hidden_context_signs_and_finalizes_the_original_spend() {
        let _process_owner = lock_process_owner_for_test();
        let material = vault_material();
        let payload = material.protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        let context = open_hidden_context(payload.as_slice(), "Café".as_bytes(), b"Cafe\xcc\x81");
        let passphrase =
            seal_core::passphrase::NativePassphrase::from_utf8("Café".as_bytes().to_vec().into())
                .unwrap();
        let account = material
            .paired_account_export_with_passphrase(&passphrase)
            .unwrap();
        let seed = hex::decode(concat!(
            "2027607ffd9ff66d6d1eac724af639883bf55433dc21e063afa8678d970e8c8f1",
            "a6bb0904839814b4ea9dabed4f88f532c92209c2dcde33ce7161d89b2095df1"
        ))
        .unwrap();
        let fixture = seal_test_host::fixture::build_independent_batch_item_for_seed_and_network(
            &seed,
            0,
            true,
            SIGNER_NETWORK,
        )
        .unwrap();
        let request = SigningRequest::new(
            RequestId::new([0x64; 32]),
            SIGNER_NETWORK,
            account.account_commitment,
            fixture.signer_pczt.clone(),
        )
        .unwrap();
        let reviewed = scan_and_review_request(request.clone());
        let review_hash = ReviewHash::new(reviewed.binding.review_hash);
        let approved = seal_spend_begin(reviewed.binding);
        assert_eq!(approved.status, SealNativeStatus::Ok);
        unsafe { seal_mobile_free(reviewed.review_json) };
        let finished =
            unsafe { seal_vault_spend_finish(approved.lease, payload.as_ptr(), payload.len()) };
        assert_eq!(finished.status, SealNativeStatus::Ok);
        let response_wire = unsafe {
            std::slice::from_raw_parts(finished.response.data, finished.response.len).to_vec()
        };
        unsafe { seal_mobile_free(finished.response) };
        let Message::SigningResponse(response) = Message::decode(&response_wire).unwrap() else {
            panic!("kind-3 response")
        };
        let finalized = seal_test_host::finalization::verify_and_finalize(
            &fixture.proven_pczt,
            &request,
            review_hash,
            &response,
        )
        .unwrap();
        assert_eq!(finalized.effect_hash, fixture.effect_hash);
        assert_eq!(finalized.txid, fixture.effect_hash);
        assert_eq!(seal_spend_abort(approved.lease), SealNativeStatus::Ok);

        let reviewed = scan_and_review_request(request);
        let approved = seal_spend_begin(reviewed.binding);
        assert_eq!(approved.status, SealNativeStatus::Ok);
        unsafe { seal_mobile_free(reviewed.review_json) };
        let foreign = other_vault_payload();
        let rejected =
            unsafe { seal_vault_spend_finish(approved.lease, foreign.as_ptr(), foreign.len()) };
        assert_eq!(rejected.status, SealNativeStatus::BindingMismatch);
        assert!(rejected.response.data.is_null());
        assert_eq!(rejected.response.len, 0);
        let close = crate::seal_passphrase_context_close_begin();
        assert_eq!(close.status, SealNativeStatus::Ok);
        assert_eq!(close.close.bytes, context.bytes);
        assert_eq!(
            crate::seal_passphrase_context_close_commit(close.close),
            SealNativeStatus::Ok
        );
    }

    #[test]
    fn hidden_spend_rejects_a_wrong_fresh_record_without_output() {
        let _process_owner = lock_process_owner_for_test();
        let payload = vault_material().protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        let context = open_hidden_context(payload.as_slice(), b"", b"");
        let reviewed = scan_and_review_with_installed_viewing(payload.as_slice());
        let approved = seal_spend_begin(reviewed.binding);
        assert_eq!(approved.status, SealNativeStatus::Ok);
        unsafe { seal_mobile_free(reviewed.review_json) };
        let foreign = other_vault_payload();
        let rejected =
            unsafe { seal_vault_spend_finish(approved.lease, foreign.as_ptr(), foreign.len()) };
        assert_eq!(rejected.status, SealNativeStatus::BindingMismatch);
        assert!(rejected.response.data.is_null());
        assert_eq!(rejected.response.len, 0);
        assert_eq!(
            seal_spend_status(approved.lease),
            SealNativeStatus::InvalidLease
        );
        let close = crate::seal_passphrase_context_close_begin();
        assert_eq!(close.status, SealNativeStatus::Ok);
        assert_eq!(close.close.bytes, context.bytes);
        assert_eq!(
            crate::seal_passphrase_context_close_commit(close.close),
            SealNativeStatus::Ok
        );
    }

    #[test]
    fn closing_hidden_before_spend_take_retires_only_that_lease() {
        let _process_owner = lock_process_owner_for_test();
        let payload = vault_material().protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        let context = open_hidden_context(payload.as_slice(), b"", b"");
        let reviewed = scan_and_review_with_installed_viewing(payload.as_slice());
        let approved = seal_spend_begin(reviewed.binding);
        assert_eq!(approved.status, SealNativeStatus::Ok);
        unsafe { seal_mobile_free(reviewed.review_json) };
        let close = crate::seal_passphrase_context_close_begin();
        assert_eq!(close.status, SealNativeStatus::Ok);
        assert_eq!(close.close.bytes, context.bytes);
        let rejected =
            unsafe { seal_vault_spend_finish(approved.lease, payload.as_ptr(), payload.len()) };
        assert_eq!(rejected.status, SealNativeStatus::InvalidLease);
        assert!(rejected.response.data.is_null());
        assert_eq!(rejected.response.len, 0);
        assert_eq!(
            crate::seal_passphrase_context_close_commit(close.close),
            SealNativeStatus::Ok
        );
    }

    #[test]
    fn invalidating_hidden_before_spend_take_returns_no_response() {
        let _process_owner = lock_process_owner_for_test();
        let payload = vault_material().protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        open_hidden_context(payload.as_slice(), b"", b"");
        let reviewed = scan_and_review_with_installed_viewing(payload.as_slice());
        let approved = seal_spend_begin(reviewed.binding);
        assert_eq!(approved.status, SealNativeStatus::Ok);
        unsafe { seal_mobile_free(reviewed.review_json) };
        assert_eq!(seal_viewing_invalidate(), SealNativeStatus::Ok);
        let rejected =
            unsafe { seal_vault_spend_finish(approved.lease, payload.as_ptr(), payload.len()) };
        assert_eq!(rejected.status, SealNativeStatus::InvalidLease);
        assert!(rejected.response.data.is_null());
        assert_eq!(rejected.response.len, 0);
    }

    #[test]
    fn real_viewing_generation_is_required_at_approval_and_finish() {
        let _process_owner = lock_process_owner_for_test();
        let payload = vault_material().protected_payload().unwrap();

        let reviewed = scan_and_review_with_installed_viewing(payload.as_slice());
        assert_eq!(seal_viewing_invalidate(), SealNativeStatus::Ok);
        assert_eq!(
            seal_spend_begin(reviewed.binding).status,
            SealNativeStatus::InvalidHandle
        );
        unsafe { seal_mobile_free(reviewed.review_json) };

        crate::install_viewing_for_test(payload.as_slice());
        let reviewed = scan_and_review_with_installed_viewing(payload.as_slice());
        let approved = seal_spend_begin(reviewed.binding);
        assert_eq!(approved.status, SealNativeStatus::Ok);
        unsafe { seal_mobile_free(reviewed.review_json) };
        assert_eq!(seal_viewing_invalidate(), SealNativeStatus::Ok);
        let finished =
            unsafe { seal_vault_spend_finish(approved.lease, payload.as_ptr(), payload.len()) };
        assert_eq!(finished.status, SealNativeStatus::InvalidLease);
        assert_eq!(
            seal_spend_status(approved.lease),
            SealNativeStatus::InvalidLease
        );
    }

    #[test]
    fn transparent_operation_typed_resource_errors_map_without_string_matching() {
        use seal_core::{spend_v2::SpendError, transparent_operation::OperationError};
        for error in [
            SpendError::ResourceBytes("measured".to_owned()),
            SpendError::ResourceCollections,
            SpendError::ResourceActions,
            SpendError::ResourceSignatures,
            SpendError::ResourceReviewItems,
            SpendError::ResourceReviewBytes,
        ] {
            assert_eq!(
                transparent_operation_resource_failure(&OperationError::Validation(error)),
                Some(SealNativeStatus::ResourceLimit)
            );
        }
        assert_eq!(
            transparent_operation_resource_failure(&OperationError::Topology("shape")),
            None
        );
    }

    #[test]
    fn scan_resource_failure_clears_only_the_matching_owner_and_allows_recovery() {
        let _process_owner = lock_process_owner_for_test();
        let frames = encode_ur_fragments(&Message::SigningRequest(request())).unwrap();
        let (_, body) = frames[0]
            .strip_prefix("ur:bytes/")
            .unwrap()
            .split_once('/')
            .unwrap();
        let over_parts = format!("ur:bytes/1-129/{body}").into_bytes();
        let oversized = vec![b'a'; seal_protocol::MAX_UR_FRAGMENT_BYTES + 1];
        for fragment in [over_parts, oversized] {
            let scan = seal_spend_scan_begin();
            assert_eq!(scan.status, SealNativeStatus::Ok);
            let mut foreign = scan.handle;
            foreign.bytes[0] ^= 1;
            let rejected =
                unsafe { seal_spend_scan_frame(foreign, fragment.as_ptr(), fragment.len()) };
            assert_eq!(rejected.status, SealNativeStatus::InvalidHandle);
            assert_eq!(seal_spend_phase(scan.handle).phase, 1);
            let rejected =
                unsafe { seal_spend_scan_frame(scan.handle, fragment.as_ptr(), fragment.len()) };
            assert_eq!(rejected.status, SealNativeStatus::ResourceLimit);
            assert_eq!(rejected.handle.bytes, [0; 32]);
            assert_eq!(
                (rejected.unique_fragments, rejected.expected_fragments),
                (0, 0)
            );
            assert_eq!(
                seal_spend_phase(scan.handle).status,
                SealNativeStatus::InvalidHandle
            );

            let fresh = seal_spend_scan_begin();
            assert_eq!(fresh.status, SealNativeStatus::Ok);
            assert_ne!(fresh.handle.bytes, scan.handle.bytes);
            for fragment in &frames {
                unsafe { seal_spend_scan_frame(fresh.handle, fragment.as_ptr(), fragment.len()) };
            }
            assert_eq!(seal_spend_phase(fresh.handle).phase, 2);
            native_api::with_owner(|owner| owner.state = SessionState::Idle).unwrap();
        }
        let scan = seal_spend_scan_begin();
        let rejected = unsafe {
            seal_spend_scan_frame(
                scan.handle,
                std::ptr::null(),
                seal_protocol::MAX_UR_FRAGMENT_BYTES + 1,
            )
        };
        assert_eq!(rejected.status, SealNativeStatus::ResourceLimit);
        assert_eq!(
            seal_spend_phase(scan.handle).status,
            SealNativeStatus::InvalidHandle
        );
    }

    #[test]
    fn zero_or_inconsistent_transport_metadata_is_malformed_not_a_resource_limit() {
        use seal_protocol::Error as E;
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
                SealNativeStatus::InvalidInput
            );
        }
        for error in [
            E::FragmentCountLimit(129),
            E::FragmentDataLimit(1537),
            E::SequenceNumberLimit(1025),
            E::ClaimedMessageLength(seal_protocol::MAX_UR_PAYLOAD_BYTES as u32 + 1),
            E::UniqueFragmentLimit,
            E::IngestAttemptLimit,
            E::CumulativeByteLimit,
        ] {
            assert_eq!(
                scan_transport_failure(error),
                SealNativeStatus::ResourceLimit
            );
        }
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
        let scan = seal_spend_scan_begin();
        let mut status = SealNativeStatus::Pending;
        for frame in encode_ur_fragments(&Message::SigningRequest(request)).unwrap() {
            status =
                unsafe { seal_spend_scan_frame(scan.handle, frame.as_ptr(), frame.len()) }.status;
        }
        assert_eq!(status, SealNativeStatus::InvalidInput);
        assert_eq!(
            seal_spend_phase(scan.handle).status,
            SealNativeStatus::InvalidHandle
        );
    }

    fn context_request_for_pczt(pczt: Vec<u8>) -> ContextSigningRequest {
        let material = vault_material();
        let envelope = vault_api::paired_account_envelope(&material).unwrap();
        let commitment = envelope
            .review_context
            .expect("authenticated Sapling review context")
            .review_context_commitment;
        ContextSigningRequest::new(
            RequestId::new([0x63; 32]),
            SIGNER_NETWORK,
            envelope.base_account.account_commitment,
            commitment,
            pczt,
        )
        .unwrap()
    }

    fn run_public_context_flow(request: ContextSigningRequest) -> ContextSigningResponse {
        native_api::with_owner(|owner| owner.state = SessionState::Idle).unwrap();
        let material = vault_material();
        let payload = material.protected_payload().unwrap();
        let expected_context = request.review_context_commitment;
        let begun = seal_spend_scan_begin();
        assert_eq!(begun.status, SealNativeStatus::Ok);
        let mut scanned = SealNativeStatus::Pending;
        for fragment in encode_ur_fragments(&Message::ContextSigningRequest(request)).unwrap() {
            scanned = unsafe {
                seal_spend_scan_frame(begun.handle, fragment.as_ptr(), fragment.len()).status
            };
        }
        assert_eq!(scanned, SealNativeStatus::Ok);
        assert_eq!(seal_spend_phase(begun.handle).phase, 2);
        assert_eq!(
            seal_spend_camera_stopped(begun.handle),
            SealNativeStatus::Ok
        );
        crate::install_viewing_for_test(payload.as_slice());
        let reviewed = seal_vault_spend_review(begun.handle);
        assert_eq!(reviewed.status, SealNativeStatus::Ok);
        let review_json = unsafe {
            std::slice::from_raw_parts(reviewed.review_json.data, reviewed.review_json.len).to_vec()
        };
        let strict = strict_review_json(&review_json).unwrap();
        let expected_signatures = strict.resource_usage.required_signatures as usize;
        unsafe { seal_mobile_free(reviewed.review_json) };

        let approved = seal_spend_begin(reviewed.binding);
        assert_eq!(approved.status, SealNativeStatus::Ok);
        let finished =
            unsafe { seal_vault_spend_finish(approved.lease, payload.as_ptr(), payload.len()) };
        assert_eq!(finished.status, SealNativeStatus::Ok);
        let response_bytes = unsafe {
            std::slice::from_raw_parts(finished.response.data, finished.response.len).to_vec()
        };
        let Message::ContextSigningResponse(response) = Message::decode(&response_bytes).unwrap()
        else {
            panic!("kind-11 response")
        };
        assert_eq!(response.review_context_commitment, expected_context);
        assert_eq!(response.request_id.as_bytes(), &reviewed.binding.request_id);
        assert_eq!(
            response.request_digest.as_bytes(),
            &reviewed.binding.request_digest
        );
        assert_eq!(
            response.review_hash.as_bytes(),
            &reviewed.binding.review_hash
        );
        assert_eq!(response.signatures.len(), expected_signatures);
        let displayed = unsafe {
            seal_spend_render_response(
                approved.lease,
                response_bytes.as_ptr(),
                response_bytes.len(),
            )
        };
        assert_eq!(displayed.status, SealNativeStatus::Ok);
        unsafe {
            seal_mobile_free(displayed.display);
            seal_mobile_free(finished.response);
        }
        assert_eq!(seal_spend_abort(approved.lease), SealNativeStatus::Ok);
        response
    }

    #[test]
    fn shared_spend_scan_excludes_the_closed_linked_tex_scan_owner() {
        let now = Instant::now();
        let handle = [0xa7; HANDLE_BYTES];
        let mut owner = SessionOwner {
            state: SessionState::SpendScanning(SpendScanningSession {
                handle,
                opened_at: now,
                reassembler: UrReassembler::new(),
            }),
        };
        let (account, extension) = vault_material().into_linked_tex_review_context().unwrap();
        assert!(matches!(
            owner.scan_begin_linked_tex(account, extension, 0, now),
            Err(StableError::SessionPending)
        ));
        assert_eq!(owner.active_handle(), Some(handle));
        owner.cancel_handle(handle, now).unwrap();
        let (account, extension) = vault_material().into_linked_tex_review_context().unwrap();
        let linked = owner
            .scan_begin_linked_tex(account, extension, 0, now)
            .unwrap();
        assert!(matches!(owner.state, SessionState::Scanning(_)));
        assert!(matches!(
            owner.cancel_handle(handle, now),
            Err(StableError::InvalidHandle)
        ));
        assert_eq!(owner.active_handle(), Some(linked));
        owner.cancel_handle(linked, now).unwrap();
    }

    #[test]
    fn keyless_preflight_private_review_and_native_finish_share_one_binding() {
        let material = vault_material();
        let payload = material.protected_payload().unwrap();
        let preflight =
            preflight_spend_v2(SpendPolicyV2::provisional(SIGNER_NETWORK), request()).unwrap();
        let context = vault_api::selected_material(payload.as_slice())
            .unwrap()
            .into_private_review_context()
            .unwrap();
        let validated = preflight.validate(&context).unwrap();
        let handle = [0x71; 32];
        let binding = binding(handle, &validated);
        let review_json = encode_review_json(validated.review(), &binding.review_hash).unwrap();
        let review: Value = serde_json::from_slice(&review_json).unwrap();
        if SIGNER_NETWORK == NetworkId::Testnet {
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
        let now = Instant::now();
        let handle = [0x29; 32];
        let mut owner = SessionOwner {
            state: SessionState::SpendScanning(SpendScanningSession {
                handle,
                opened_at: now,
                reassembler: UrReassembler::new(),
            }),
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
                        request: SpendPreflightRequest::Legacy(
                            preflight_spend_v2(SpendPolicyV2::provisional(SIGNER_NETWORK), request)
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
    fn public_native_flow_scans_reviews_and_finishes_the_vault_request() {
        let _process_owner = lock_process_owner_for_test();
        let material = vault_material();
        let payload = material.protected_payload().unwrap();
        let begun = seal_spend_scan_begin();
        assert_eq!(begun.status, SealNativeStatus::Ok);
        let phase = seal_spend_phase(begun.handle);
        assert_eq!(phase.status, SealNativeStatus::Ok);
        assert_eq!(phase.phase, 1);
        assert!(phase.remaining_ms <= 120_000 && phase.remaining_ms > 0);
        assert_eq!(
            seal_spend_phase(SealNativeToken { bytes: [0x99; 32] }).status,
            SealNativeStatus::InvalidHandle
        );
        let mut scanned = SealNativeStatus::Pending;
        for fragment in encode_ur_fragments(&Message::SigningRequest(paired_request())).unwrap() {
            let result =
                unsafe { seal_spend_scan_frame(begun.handle, fragment.as_ptr(), fragment.len()) };
            scanned = result.status;
        }
        assert_eq!(scanned, SealNativeStatus::Ok);
        assert_eq!(seal_spend_phase(begun.handle).phase, 2);
        assert_eq!(
            seal_spend_camera_stopped(begun.handle),
            SealNativeStatus::Ok
        );
        assert_eq!(seal_spend_phase(begun.handle).phase, 3);
        crate::install_viewing_for_test(payload.as_slice());
        let reviewed = seal_vault_spend_review(begun.handle);
        assert_eq!(reviewed.status, SealNativeStatus::Ok);
        assert_eq!(seal_spend_phase(begun.handle).phase, 5);
        assert!(!reviewed.review_json.data.is_null());
        assert!(reviewed.review_json.len <= MAX_REVIEW_JSON_BYTES);
        unsafe { seal_mobile_free(reviewed.review_json) };

        let approved = seal_spend_begin(reviewed.binding);
        assert_eq!(approved.status, SealNativeStatus::Ok);
        assert_eq!(
            seal_spend_phase(begun.handle).status,
            SealNativeStatus::InvalidHandle
        );
        assert_eq!(seal_spend_phase(approved.lease).phase, 6);
        let finished =
            unsafe { seal_vault_spend_finish(approved.lease, payload.as_ptr(), payload.len()) };
        assert_eq!(finished.status, SealNativeStatus::Ok);
        assert_eq!(seal_spend_phase(approved.lease).phase, 8);
        let response_bytes = unsafe {
            std::slice::from_raw_parts(finished.response.data, finished.response.len).to_vec()
        };
        let Message::SigningResponse(response) = Message::decode(&response_bytes).unwrap() else {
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
            seal_spend_render_response(
                approved.lease,
                response_bytes.as_ptr(),
                response_bytes.len(),
            )
        };
        assert_eq!(displayed.status, SealNativeStatus::Ok);
        assert!(!displayed.display.data.is_null());
        assert!(displayed.display.len <= display::MAX_SPEND_DISPLAY_BYTES);
        unsafe { seal_mobile_free(displayed.display) };
        unsafe { seal_mobile_free(finished.response) };
        assert_eq!(seal_spend_abort(approved.lease), SealNativeStatus::Ok);
        native_api::with_owner(|owner| assert!(matches!(owner.state, SessionState::Idle))).unwrap();
    }

    #[test]
    fn ordinary_review_selects_only_an_exact_legacy_or_paired_commitment() {
        let _process_owner = lock_process_owner_for_test();
        let material = vault_material();
        let payload = material.protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());

        let historical = scan_and_review_request(request());
        assert_eq!(historical.status, SealNativeStatus::Ok);
        unsafe { seal_mobile_free(historical.review_json) };
        native_api::with_owner(|owner| owner.state = SessionState::Idle).unwrap();

        let request = request();
        let foreign = SigningRequest::new(
            request.request_id,
            request.network,
            seal_protocol::AccountCommitment::new([0x91; 32]),
            request.into_pczt(),
        )
        .unwrap();
        let begun = seal_spend_scan_begin();
        for fragment in encode_ur_fragments(&Message::SigningRequest(foreign)).unwrap() {
            let _ =
                unsafe { seal_spend_scan_frame(begun.handle, fragment.as_ptr(), fragment.len()) };
        }
        assert_eq!(
            seal_spend_camera_stopped(begun.handle),
            SealNativeStatus::Ok
        );
        assert_eq!(
            seal_vault_spend_review(begun.handle).status,
            SealNativeStatus::SigningFailed
        );
    }

    #[test]
    fn protected_pairing_export_and_context_flow_work_on_the_selected_network() {
        let _process_owner = lock_process_owner_for_test();
        let material = vault_material();
        let payload = material.protected_payload().unwrap();
        let historical = material.paired_account_export().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        let exported = crate::export_api::export_for_test(9, payload.as_slice());
        assert_eq!(exported.status, SealNativeStatus::Ok);
        let bytes = unsafe {
            std::slice::from_raw_parts(exported.response.data, exported.response.len).to_vec()
        };
        let Message::AccountPairingEnvelopeV1(envelope) = Message::decode(&bytes).unwrap() else {
            panic!("kind-9 pairing envelope")
        };
        assert_eq!(
            envelope.base_account.account_commitment,
            historical.account_commitment
        );
        assert_eq!(
            envelope.base_account.canonical_ufvk,
            historical.canonical_ufvk
        );
        assert_eq!(
            envelope.base_account.seed_fingerprint,
            historical.seed_fingerprint
        );
        assert!(envelope.review_context.is_some());
        seal_core::transparent_operation::TransparentOperationContext::from_pairing(&envelope)
            .unwrap();
        assert!(display::account_display(&hex::encode(&bytes)).is_err());
        let rendered = unsafe { seal_vault_render_pairing_context(bytes.as_ptr(), bytes.len()) };
        assert_eq!(rendered.status, SealNativeStatus::Ok);
        let display = unsafe {
            std::slice::from_raw_parts(rendered.display.data, rendered.display.len).to_vec()
        };
        let display_json: Value = serde_json::from_slice(&display).unwrap();
        assert_eq!(display_json["kind"], "account");
        assert!(display_json.get("accountCommitment").is_none());
        assert!(display_json.get("seedFingerprint").is_none());
        assert!(display_json.get("transparentAccountPubkey").is_none());
        unsafe {
            seal_mobile_free(rendered.display);
            seal_mobile_free(exported.response);
        }

        let request = request();
        let response = run_public_context_flow(context_request_for_pczt(request.into_pczt()));
        assert!(!response.signatures.is_empty());
    }

    #[test]
    fn foreign_account_producer_fixtures_fail_at_protected_context_review() {
        let _global = crate::global_c_abi_test_guard();
        if SIGNER_NETWORK == NetworkId::Mainnet {
            return;
        }
        let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fixtures/producer-contract");
        for name in ["maximum-no-change", "v5-orchard-to-sapling"] {
            native_api::with_owner(|owner| owner.state = SessionState::Idle).unwrap();
            let material = vault_material();
            let payload = material.protected_payload().unwrap();
            crate::install_viewing_for_test(payload.as_slice());
            let pczt = std::fs::read(root.join(name).join("signer.pczt")).unwrap();
            let request = context_request_for_pczt(pczt);
            let begun = seal_spend_scan_begin();
            assert_eq!(begun.status, SealNativeStatus::Ok, "{name}");
            let mut scanned = SealNativeStatus::Pending;
            for fragment in encode_ur_fragments(&Message::ContextSigningRequest(request)).unwrap() {
                scanned = unsafe {
                    seal_spend_scan_frame(begun.handle, fragment.as_ptr(), fragment.len()).status
                };
            }
            assert_eq!(scanned, SealNativeStatus::Ok, "{name}");
            assert_eq!(
                seal_spend_camera_stopped(begun.handle),
                SealNativeStatus::Ok
            );
            let reviewed = seal_vault_spend_review(begun.handle);
            assert_eq!(reviewed.status, SealNativeStatus::SigningFailed, "{name}");
            native_api::with_owner(|owner| {
                assert!(matches!(owner.state, SessionState::Idle), "{name}")
            })
            .unwrap();
        }
    }

    #[test]
    fn context_commitment_and_fresh_protected_seed_are_rechecked() {
        let _process_owner = lock_process_owner_for_test();
        let material = vault_material();
        let payload = material.protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        let valid = context_request_for_pczt(request().into_pczt());
        let substituted = ContextSigningRequest::new(
            valid.request_id,
            valid.network,
            valid.account_commitment,
            ReviewContextCommitment::new([0xa7; 32]),
            valid.pczt().to_vec(),
        )
        .unwrap();
        let begun = seal_spend_scan_begin();
        for fragment in encode_ur_fragments(&Message::ContextSigningRequest(substituted)).unwrap() {
            unsafe { seal_spend_scan_frame(begun.handle, fragment.as_ptr(), fragment.len()) };
        }
        assert_eq!(
            seal_spend_camera_stopped(begun.handle),
            SealNativeStatus::Ok
        );
        let rejected = seal_vault_spend_review(begun.handle);
        assert_eq!(rejected.status, SealNativeStatus::SigningFailed);

        let other_network = match SIGNER_NETWORK {
            NetworkId::Mainnet => NetworkId::Testnet,
            NetworkId::Testnet => NetworkId::Mainnet,
        };
        let wrong_network = ContextSigningRequest::new(
            valid.request_id,
            other_network,
            valid.account_commitment,
            valid.review_context_commitment,
            valid.pczt().to_vec(),
        )
        .unwrap();
        let begun = seal_spend_scan_begin();
        let mut status = SealNativeStatus::Pending;
        for fragment in encode_ur_fragments(&Message::ContextSigningRequest(wrong_network)).unwrap()
        {
            status = unsafe {
                seal_spend_scan_frame(begun.handle, fragment.as_ptr(), fragment.len()).status
            };
        }
        assert_eq!(status, SealNativeStatus::InvalidInput);
        assert_eq!(
            seal_spend_camera_stopped(begun.handle),
            SealNativeStatus::InvalidHandle
        );

        let begun = seal_spend_scan_begin();
        for fragment in encode_ur_fragments(&Message::ContextSigningRequest(valid)).unwrap() {
            unsafe { seal_spend_scan_frame(begun.handle, fragment.as_ptr(), fragment.len()) };
        }
        assert_eq!(
            seal_spend_camera_stopped(begun.handle),
            SealNativeStatus::Ok
        );
        crate::install_viewing_for_test(payload.as_slice());
        let reviewed = seal_vault_spend_review(begun.handle);
        assert_eq!(reviewed.status, SealNativeStatus::Ok);
        unsafe { seal_mobile_free(reviewed.review_json) };
        let approved = seal_spend_begin(reviewed.binding);
        assert_eq!(approved.status, SealNativeStatus::Ok);

        let foreign_draft = VaultDraft::generate_for_network(SIGNER_NETWORK).unwrap();
        let foreign_words = foreign_draft.word_indices().unwrap();
        let foreign_answers = Zeroizing::new(
            foreign_draft
                .confirmation_positions()
                .map(|position| foreign_words[position as usize]),
        );
        let foreign = foreign_draft.confirm(foreign_answers.as_slice()).unwrap();
        let foreign_payload = foreign.protected_payload().unwrap();
        let rejected = unsafe {
            seal_vault_spend_finish(
                approved.lease,
                foreign_payload.as_ptr(),
                foreign_payload.len(),
            )
        };
        assert_eq!(rejected.status, SealNativeStatus::BindingMismatch);
        assert_eq!(
            seal_spend_status(approved.lease),
            SealNativeStatus::InvalidLease
        );
    }

    #[test]
    fn maximum_signature_response_reaches_qr_rendering() {
        let _process_owner = lock_process_owner_for_test();
        let lease = SealNativeToken { bytes: [0x81; 32] };
        let binding = SealSpendBinding {
            handle: SealNativeToken { bytes: [0x80; 32] },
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
        assert!(encoded.len() > native_api::MAX_RESPONSE_DISPLAY_INPUT);
        assert!(encoded.len() <= MAX_SPEND_RESPONSE_DISPLAY_INPUT);
        native_api::with_owner(|owner| {
            owner.state = SessionState::SpendResponded(SpendRespondedSession {
                handle: binding.handle.bytes,
                opened_at: Instant::now(),
                lease: Zeroizing::new(lease.bytes),
                binding: Zeroizing::new(binding),
                required,
                review_context_commitment: None,
                response_sha256: Zeroizing::new(Sha256::digest(&encoded).into()),
                render_stage: SpendRenderStage::Ready,
            });
        })
        .unwrap();

        let displayed =
            unsafe { seal_spend_render_response(lease, encoded.as_ptr(), encoded.len()) };
        assert_eq!(displayed.status, SealNativeStatus::Ok);
        assert!(!displayed.display.data.is_null());
        assert!(displayed.display.len <= display::MAX_SPEND_DISPLAY_BYTES);
        unsafe { seal_mobile_free(displayed.display) };
        assert_eq!(seal_spend_abort(lease), SealNativeStatus::Ok);
    }

    #[test]
    fn wrong_lease_seed_network_and_stale_handle_fail_closed() {
        let material = vault_material();
        let payload = material.protected_payload().unwrap();
        let context = vault_api::selected_material(payload.as_slice())
            .unwrap()
            .into_private_review_context()
            .unwrap();
        let validated = preflight_spend_v2(SpendPolicyV2::provisional(SIGNER_NETWORK), request())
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
            .into_private_review_context()
            .unwrap();
        let validated = preflight_spend_v2(SpendPolicyV2::provisional(SIGNER_NETWORK), request())
            .unwrap()
            .validate(&context)
            .unwrap();
        let binding = binding([0x39; 32], &validated);
        let operation = NativeSpendOperation::begin(validated, observed(binding)).unwrap();
        let lease = *operation.lease_bytes();
        let other = VaultDraft::generate_for_network(SIGNER_NETWORK).unwrap();
        let other_words = other.word_indices().unwrap();
        let other_answers = Zeroizing::new(
            other
                .confirmation_positions()
                .map(|position| other_words[position as usize]),
        );
        let other = other.confirm(other_answers.as_slice()).unwrap();
        assert!(other.finish_spend(operation, &lease).is_err());

        let foreign_network = match SIGNER_NETWORK {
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
        let expected = match SIGNER_NETWORK {
            NetworkId::Testnet => SealNativeStatus::NetworkMismatch,
            NetworkId::Mainnet => SealNativeStatus::AdoptionRequired,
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
                reassembler: UrReassembler::new(),
            }),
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
        if SIGNER_NETWORK == NetworkId::Mainnet {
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
            "v5-orchard-to-sapling",
            "v6-ironwood-to-transparent",
            "v6-ironwood-to-sapling",
            "v6-both-input-pools",
            "immediate-migration-17-inputs",
        ] {
            let request = seal_protocol::SigningRequest::new(
                seal_protocol::RequestId::new([0x52; 32]),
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
}
