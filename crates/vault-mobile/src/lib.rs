//! Shared mobile request owner and separate JSON/direct-native boundaries.

mod address_api;
mod branch_admission;
#[cfg(test)]
#[path = "../tests/support/derived_wire_fixtures.rs"]
mod derived_wire_fixtures;
mod display;
mod export_api;
mod native_api;
mod one_time_policy;
mod phrase_api;
mod qr_lifetime;
mod request_profile;
mod round_abi;
pub mod round_api;
mod scan_worker;
#[cfg(all(test, any(target_arch = "aarch64", target_arch = "x86_64")))]
#[path = "../../test-support/secret_memory.rs"]
mod secret_memory;
mod spend_api;
mod unified_scan_api;
#[cfg(target_os = "android")]
mod vault_android;
mod vault_api;
#[cfg(any(target_os = "android", all(test, unix)))]
mod vault_files;
mod viewing_api;
mod wallet_api;
pub use address_api::{
    VaultAddressClassificationResult, VaultAddressVerificationResult,
    vault_address_classify_candidate, vault_address_scan_begin, vault_custody_verify_address,
};
pub use export_api::{
    vault_custody_export_begin, vault_custody_export_cancel, vault_custody_export_finish,
};
pub use native_api::{
    VaultNativeBatchBinding, VaultNativeBinding, VaultNativeDisplayResult, VaultNativeFinishResult,
    VaultNativeLeaseResult, VaultNativeRollbackResult, VaultNativeStatus, VaultNativeToken,
    vault_native_abort, vault_native_begin, vault_native_begin_independent_batch,
    vault_native_cancel_handle, vault_native_finish, vault_native_render_response,
    vault_native_rollback, vault_native_status,
};
pub use one_time_policy::vault_one_time_address_verification_policy_set;
pub use phrase_api::{
    VaultPhraseBeginResult, vault_custody_reveal_phrase, vault_phrase_reveal_begin,
};
pub use qr_lifetime::{
    VaultQrLifetimeLeaseResult, VaultQrLifetimePolicyResult, vault_qr_lifetime_policy,
    vault_qr_lifetime_policy_set,
};
pub use request_profile::vault_request_profile;
pub use round_abi::{
    VaultRoundDeliveryResult, VaultRoundDisplayResult, VaultRoundFrameResult,
    VaultRoundHiddenAcknowledgeResult, VaultRoundHiddenResult, VaultRoundLeaseResult,
    VaultRoundResponseHandle, VaultRoundResponseResult, VaultRoundReviewResult,
    VaultRoundScanResult, VaultRoundScanStatusResult, vault_custody_round_finish,
    vault_custody_round_review, vault_custody_round_scan_begin, vault_round_acknowledge_hidden,
    vault_round_approve, vault_round_camera_stopped, vault_round_cancel_intake,
    vault_round_conceal_request, vault_round_mark_delivery_lost, vault_round_redisplay,
    vault_round_response_frame, vault_round_rollback, vault_round_scan_frame,
    vault_round_scan_status, vault_round_terminal_cancel, vault_unified_scan_adopt_round,
};
pub use spend_api::{
    VaultIndependentBatchReviewResult, VaultSpendBinding, VaultSpendPhaseResult,
    VaultSpendReviewResult, VaultSpendScanResult, vault_custody_independent_batch_review,
    vault_custody_spend_finish, vault_custody_spend_review, vault_spend_abort, vault_spend_begin,
    vault_spend_camera_stopped, vault_spend_phase, vault_spend_render_response,
    vault_spend_rollback, vault_spend_scan_begin, vault_spend_scan_frame, vault_spend_status,
};
pub use unified_scan_api::{
    vault_unified_scan_adopt_address, vault_unified_scan_adopt_spend, vault_unified_scan_begin,
};
pub use vault_api::{
    VaultBackupCheckResult, VaultDiceMutationResult, VaultScanResult, vault_custody_abort,
    vault_custody_begin_independent_batch_review_scan,
    vault_custody_begin_multiple_recipient_review_scan, vault_custody_begin_review_scan,
    vault_custody_challenge, vault_custody_check_confirmation, vault_custody_complete_restore,
    vault_custody_confirm, vault_custody_create, vault_custody_create_dice,
    vault_custody_dice_append, vault_custody_dice_base_words, vault_custody_dice_finish,
    vault_custody_dice_undo, vault_custody_dictionary, vault_custody_network_status,
    vault_custody_render_account, vault_custody_restore, vault_custody_validate,
    vault_custody_words,
};
pub use viewing_api::wallet_selection;
pub use viewing_api::{
    VaultPassphraseContextBeginResult, VaultPassphraseContextCloseResult,
    VaultPassphraseContextStateResult, VaultViewingInstallResult,
    vault_custody_passphrase_context_prepare, vault_custody_viewing_install_prepare,
    vault_passphrase_context_begin, vault_passphrase_context_cancel,
    vault_passphrase_context_close_begin, vault_passphrase_context_close_commit,
    vault_passphrase_context_commit, vault_passphrase_context_status,
    vault_passphrase_context_submit, vault_viewing_install_begin, vault_viewing_install_cancel,
    vault_viewing_install_commit, vault_viewing_invalidate, vault_viewing_status,
};
pub use wallet_api::vault_wallet_call;

use std::{
    panic::{AssertUnwindSafe, catch_unwind},
    ptr,
    sync::{Mutex, OnceLock},
    time::{Duration, Instant},
};

use serde::{Deserialize, Serialize};
use vault_core::independent_batch::{
    IndependentBatchPolicy, IndependentBatchReview, ValidatedIndependentBatchRequest,
    validate_independent_batch_request,
};
use vault_core::multiple_recipient::{
    MultipleRecipientPolicy, MultipleRecipientReview, ValidatedMultipleRecipientRequest,
    validate_multiple_recipient_signing_request,
};
use vault_core::{
    AccountContext, Policy, ValidatedRequest, signing_account::SigningAccountContext,
    validate_signing_request,
};
#[cfg(test)]
use vault_protocol::UrMessageType;
use vault_protocol::{Message, NetworkId, ReceiveStatus, UrReassembler};
use zeroize::{Zeroize, Zeroizing};

const MAX_INPUT_BYTES: usize = 256 * 1024;
pub(crate) const MAX_OUTPUT_BYTES: usize = 256 * 1024;
const HANDLE_BYTES: usize = 32;
const SESSION_TIMEOUT: Duration = Duration::from_secs(120);

use network_api::selected_network;
pub use network_api::{
    VaultNetworkStateResult, VaultNetworkSwitchResult, vault_network_bind_current,
    vault_network_state, vault_network_switch_begin, vault_network_switch_cancel,
    vault_network_switch_commit, vault_network_switch_prepare, vault_network_wallet_removed,
};
use viewing_api::network as network_api;

/// Returns the selected protocol `NetworkId` wire value (mainnet 1, testnet 2).
#[unsafe(no_mangle)]
pub extern "C" fn vault_signer_network() -> u32 {
    let _network_entry = crate::network_api::entry();
    selected_network() as u32
}

/// Returns public core support metadata without a custody or request owner.
/// Free the returned UTF-8 buffer with [`vault_mobile_free`].
#[unsafe(no_mangle)]
pub extern "C" fn vault_supported_network_upgrade_name() -> VaultMobileBuffer {
    into_buffer(
        vault_core::SupportedConsensusBranch::latest()
            .display_name()
            .as_bytes()
            .to_vec(),
    )
}

/// Classifies a bounded ASCII typed-UR header without reading its body.
/// Unknown protocol-namespace types return 8 for local update guidance.
/// Other unknown or malformed headers return zero.
///
/// # Safety
/// `data` must remain valid, readable, and unchanged for `len` bytes during
/// this call, with no concurrent mutation.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_ur_message_type(data: *const u8, len: usize) -> u32 {
    catch_unwind(AssertUnwindSafe(|| {
        if data.is_null() || len == 0 {
            return vault_protocol::UrMessageType::Unknown as u32;
        }
        // SAFETY: The caller keeps `len` readable bytes alive. Only the bounded
        // header is inspected; this classifier never reads or copies the body.
        let bytes = unsafe {
            std::slice::from_raw_parts(data, len.min(vault_protocol::MAX_UR_TYPE_HEADER_BYTES))
        };
        native_ur_message_type(bytes)
    }))
    .unwrap_or(vault_protocol::UrMessageType::Unknown as u32)
}

pub(crate) fn native_ur_message_type(bytes: &[u8]) -> u32 {
    let kind = vault_protocol::ur_message_type_bytes(bytes);
    if kind == vault_protocol::UrMessageType::Unknown
        && vault_protocol::is_protocol_ur_type_bytes(bytes)
    {
        8
    } else {
        kind as u32
    }
}

pub(crate) fn unsupported_request_status(fragment: &str) -> VaultNativeStatus {
    if native_ur_message_type(fragment.as_bytes()) == 8 {
        VaultNativeStatus::UnsupportedVersion
    } else {
        VaultNativeStatus::UnsupportedRequest
    }
}

static OWNER: OnceLock<Mutex<SessionOwner>> = OnceLock::new();

/// Poison is process-sticky. Cleanup may recover contents solely to erase them;
/// normal admission/approval/publication never recovers a poisoned owner.
pub(crate) fn ensure_custody_healthy() -> Result<(), VaultNativeStatus> {
    if OWNER.get().is_some_and(Mutex::is_poisoned)
        || viewing_api::is_poisoned()
        || vault_api::is_poisoned()
    {
        Err(VaultNativeStatus::Internal)
    } else {
        Ok(())
    }
}

#[cfg(test)]
static PROCESS_OWNER_TEST_LOCK: Mutex<()> = Mutex::new(());

#[cfg(test)]
pub(crate) struct ProcessOwnerTestGuard {
    _serial: std::sync::MutexGuard<'static, ()>,
}

#[cfg(test)]
fn reset_process_owner_for_test() {
    qr_lifetime::reset_for_test();
    one_time_policy::reset_for_test();
    let owner = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
    let mut state = owner
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    let retired = std::mem::take(&mut *state);
    drop(state);
    drop(retired);
    owner.clear_poison();
    viewing_api::reset_for_test();
    vault_api::reset_poison_for_test();
}

#[cfg(test)]
pub(crate) fn install_viewing_for_test(payload: &[u8]) {
    if vault_viewing_status() == VaultNativeStatus::Ok {
        return;
    }
    let begun = vault_viewing_install_begin();
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    // SAFETY: The test-owned protected record remains readable for this call.
    assert_eq!(
        unsafe {
            vault_custody_viewing_install_prepare(begun.install, payload.as_ptr(), payload.len())
        },
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_viewing_install_commit(begun.install),
        VaultNativeStatus::Ok
    );
    assert_eq!(
        unsafe { vault_network_bind_current([1u8; 32].as_ptr(), 32) },
        VaultNativeStatus::Ok
    );
}

#[cfg(test)]
fn lock_process_owner_for_test() -> ProcessOwnerTestGuard {
    let serial = PROCESS_OWNER_TEST_LOCK.lock().unwrap_or_else(|poisoned| {
        PROCESS_OWNER_TEST_LOCK.clear_poison();
        poisoned.into_inner()
    });
    reset_process_owner_for_test();
    ProcessOwnerTestGuard { _serial: serial }
}

#[cfg(test)]
pub(crate) fn global_c_abi_test_guard() -> ProcessOwnerTestGuard {
    lock_process_owner_for_test()
}

#[cfg(test)]
impl Drop for ProcessOwnerTestGuard {
    fn drop(&mut self) {
        reset_process_owner_for_test();
    }
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "lowercase", deny_unknown_fields)]
enum Command {
    ScanFrame { handle: String, fragment: String },
    Review { handle: String },
    Cancel { handle: String },
    Reset {},
}

impl Command {
    fn zeroize(&mut self) {
        match self {
            Self::ScanFrame { handle, fragment } => {
                handle.zeroize();
                fragment.zeroize();
            }
            Self::Review { handle } | Self::Cancel { handle } => handle.zeroize(),
            Self::Reset {} => {}
        }
    }
}

impl Drop for Command {
    fn drop(&mut self) {
        self.zeroize();
    }
}

struct PendingSession {
    handle: [u8; HANDLE_BYTES],
    lifetime: qr_lifetime::QrLifetime,
    viewing_generation: u64,
    request: PendingRequest,
}

enum PendingRequest {
    Ordinary(ValidatedRequest),
    MultipleRecipient(ValidatedMultipleRecipientRequest),
    IndependentBatch(ValidatedIndependentBatchRequest),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum SigningProfile {
    Ordinary,
    MultipleRecipientV1,
    IndependentTransactionBatchV1,
}

impl PendingRequest {
    fn profile(&self) -> SigningProfile {
        match self {
            Self::Ordinary(_) => SigningProfile::Ordinary,
            Self::MultipleRecipient(_) => SigningProfile::MultipleRecipientV1,
            Self::IndependentBatch(_) => SigningProfile::IndependentTransactionBatchV1,
        }
    }

    fn action_count(&self) -> u32 {
        match self {
            Self::Ordinary(request) => request.review().action_count,
            Self::MultipleRecipient(request) => request.review().action_count,
            Self::IndependentBatch(request) => request.review().items.len() as u32,
        }
    }

    #[cfg(test)]
    fn binding_bytes(&self) -> ([u8; 32], [u8; 32], [u8; 32]) {
        match self {
            Self::Ordinary(request) => (
                *request.request_digest().as_bytes(),
                *request.review_hash().as_bytes(),
                *request.effect_hash(),
            ),
            Self::MultipleRecipient(request) => (
                *request.request_digest().as_bytes(),
                *request.review_hash().as_bytes(),
                *request.effect_hash(),
            ),
            Self::IndependentBatch(request) => (
                *request.batch_digest().as_bytes(),
                *request.review_hash(),
                [0; 32],
            ),
        }
    }
}

struct ScanAuthority(SigningAccountContext);

impl ScanAuthority {
    fn account(&self) -> &AccountContext {
        self.0.account_context()
    }

    fn signing_account(&self) -> &SigningAccountContext {
        &self.0
    }
}

struct ScanningSession {
    handle: [u8; HANDLE_BYTES],
    opened_at: Instant,
    lifetime: qr_lifetime::QrLifetime,
    viewing_generation: u64,
    authority: ScanAuthority,
    profile: SigningProfile,
    reassembler: UrReassembler,
}

#[derive(Default)]
enum SessionState {
    #[default]
    Idle,
    Phrase(phrase_api::PhraseSession),
    Address(address_api::AddressSession),
    UnifiedScan(unified_scan_api::UnifiedScanSession),
    Scanning(ScanningSession),
    Receiving(scan_worker::Receiving),
    Reviewing(PendingSession),
    Authorizing(native_api::AuthorizingSession),
    Signing(native_api::SigningSession),
    Responded(native_api::RespondedSession),
    SpendScanning(spend_api::SpendScanningSession),
    SpendAwaitingCameraStop(spend_api::SpendPreflightSession),
    SpendAwaitingReview(spend_api::SpendPreflightSession),
    SpendReviewAuthenticating(spend_api::SpendClaimSession),
    SpendReviewing(Box<spend_api::SpendReviewSession>),
    SpendAuthorizing(Box<spend_api::SpendAuthorizingSession>),
    SpendSigning(spend_api::SpendSigningSession),
    SpendResponded(spend_api::SpendRespondedSession),
    ExportAuthorizing(export_api::ExportAuthorizingSession),
    Exporting(export_api::ExportingSession),
    Round(Box<round_api::RoundSession>),
}

#[derive(Default)]
struct SessionOwner {
    state: SessionState,
    // A cancelled intake still drains before a new operation is admitted.
    scan_worker: std::sync::Weak<()>,
}

#[derive(Clone, Copy, Debug)]
enum StableError {
    InputTooLarge,
    InvalidInput,
    InvalidUtf8,
    InvalidJson,
    #[cfg(test)]
    InvalidHex,
    InvalidAccount,
    InvalidRequest,
    InvalidFragment,
    TransportLimit,
    WrongNetwork,
    BindingMismatch,
    SigningFailed,
    UnsupportedRequest,
    UnsupportedVersion,
    UnsupportedAddress,
    ConsensusBranchExpiry,
    SessionPending,
    InvalidHandle,
    SessionExpired,
    InternalError,
}

impl StableError {
    const fn code(self) -> &'static str {
        match self {
            Self::InputTooLarge => "input_too_large",
            Self::InvalidInput => "invalid_input",
            Self::InvalidUtf8 => "invalid_utf8",
            Self::InvalidJson => "invalid_json",
            #[cfg(test)]
            Self::InvalidHex => "invalid_hex",
            Self::InvalidAccount => "invalid_account",
            Self::InvalidRequest => "invalid_request",
            Self::InvalidFragment => "invalid_fragment",
            Self::TransportLimit => "transport_limit",
            Self::WrongNetwork => "wrong_network",
            Self::BindingMismatch => "binding_mismatch",
            Self::SigningFailed => "signing_failed",
            Self::UnsupportedRequest => "unsupported_request",
            Self::UnsupportedVersion => "unsupported_version",
            Self::UnsupportedAddress => "unsupported_address",
            Self::ConsensusBranchExpiry => "consensus_branch_expiry",
            Self::SessionPending => "session_pending",
            Self::InvalidHandle => "invalid_handle",
            Self::SessionExpired => "session_expired",
            Self::InternalError => "internal_error",
        }
    }
}

fn validation_failure(error: vault_core::Error) -> StableError {
    stable_validation_status(validation_status(error))
}

fn stable_validation_status(status: VaultNativeStatus) -> StableError {
    match status {
        VaultNativeStatus::NetworkMismatch => StableError::WrongNetwork,
        VaultNativeStatus::BindingMismatch => StableError::BindingMismatch,
        VaultNativeStatus::SigningFailed => StableError::SigningFailed,
        VaultNativeStatus::ResourceLimit => StableError::TransportLimit,
        VaultNativeStatus::UnsupportedSapling => StableError::UnsupportedAddress,
        VaultNativeStatus::ConsensusBranchExpiry => StableError::ConsensusBranchExpiry,
        VaultNativeStatus::Internal => StableError::InternalError,
        _ => StableError::InvalidInput,
    }
}

fn validation_status(error: vault_core::Error) -> VaultNativeStatus {
    use vault_core::Error;
    match error {
        Error::NetworkMismatch => VaultNativeStatus::NetworkMismatch,
        Error::AccountCommitmentMismatch
        | Error::SeedDoesNotMatchAccount
        | Error::RequestDigestMismatch
        | Error::AuthorizationBindingMismatch => VaultNativeStatus::BindingMismatch,
        Error::PcztTooLarge | Error::CollectionTooLarge | Error::ResourceLimit => {
            VaultNativeStatus::ResourceLimit
        }
        Error::UnsupportedSapling => VaultNativeStatus::UnsupportedSapling,
        Error::ConsensusBranchExpiry => VaultNativeStatus::ConsensusBranchExpiry,
        Error::Signing(_) | Error::MissingProducedSignature(_) => VaultNativeStatus::SigningFailed,
        Error::Internal(_) => VaultNativeStatus::Internal,
        _ => VaultNativeStatus::InvalidInput,
    }
}

fn independent_batch_validation_status(
    error: vault_core::independent_batch::IndependentBatchError,
) -> VaultNativeStatus {
    use vault_core::independent_batch::IndependentBatchError;
    match error {
        IndependentBatchError::Policy(source)
        | IndependentBatchError::Ordinary { source, .. }
        | IndependentBatchError::Seed(source)
        | IndependentBatchError::Signing { source, .. } => validation_status(source),
        IndependentBatchError::ItemBinding(_)
        | IndependentBatchError::AuthorizationBindingMismatch => VaultNativeStatus::BindingMismatch,
        _ => VaultNativeStatus::InvalidInput,
    }
}

fn independent_batch_validation_failure(
    error: vault_core::independent_batch::IndependentBatchError,
) -> StableError {
    stable_validation_status(independent_batch_validation_status(error))
}

#[derive(Serialize)]
struct ErrorResponse {
    ok: bool,
    error: &'static str,
}

#[derive(Serialize)]
struct OkResponse {
    ok: bool,
}

#[cfg(test)]
#[derive(Serialize)]
struct ScanBeginResponse {
    ok: bool,
    handle: String,
    status: &'static str,
    lifetime: qr_lifetime::QrLifetimeJson,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ScanProgressResponse {
    ok: bool,
    handle: String,
    status: &'static str,
    unique_fragments: usize,
    expected_fragments: u32,
    lifetime: qr_lifetime::QrLifetimeJson,
}

/// Presentation-only derived facts stay outside core postcard/CBOR hashes.
#[derive(Serialize)]
struct FeeWarningReview<'a, T: Serialize> {
    #[serde(flatten)]
    source: &'a T,
    fee_above_standard: bool,
}

#[derive(Serialize)]
struct IndependentBatchItemReviewJson<'a> {
    index: u32,
    request_id: &'a [u8; 32],
    request_digest: &'a [u8; 32],
    review_hash: &'a [u8; 32],
    effect_hash: &'a [u8; 32],
    review: FeeWarningReview<'a, vault_core::Review>,
}

#[derive(Serialize)]
struct IndependentBatchReviewJson<'a> {
    network: vault_core::ReviewNetwork,
    account_commitment: &'a [u8; 32],
    batch_id: &'a [u8; 32],
    batch_digest: &'a [u8; 32],
    items: Vec<IndependentBatchItemReviewJson<'a>>,
    total_recipient_zat: u64,
    total_fee_zat: u64,
    total_debit_zat: u64,
    fee_above_standard: bool,
}

impl<'a> From<&'a IndependentBatchReview> for IndependentBatchReviewJson<'a> {
    fn from(source: &'a IndependentBatchReview) -> Self {
        let items: Vec<_> = source
            .items
            .iter()
            .map(|item| IndependentBatchItemReviewJson {
                index: item.index,
                request_id: &item.request_id,
                request_digest: &item.request_digest,
                review_hash: &item.review_hash,
                effect_hash: &item.effect_hash,
                review: FeeWarningReview {
                    source: &item.review,
                    fee_above_standard: item.review.fee_above_standard(),
                },
            })
            .collect();
        let fee_above_standard = items.iter().any(|item| item.review.fee_above_standard);
        Self {
            network: source.network,
            account_commitment: &source.account_commitment,
            batch_id: &source.batch_id,
            batch_digest: &source.batch_digest,
            items,
            total_recipient_zat: source.total_recipient_zat,
            total_fee_zat: source.total_fee_zat,
            total_debit_zat: source.total_debit_zat,
            fee_above_standard,
        }
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ReviewResponse<'a> {
    ok: bool,
    handle: String,
    review: FeeWarningReview<'a, vault_core::Review>,
    review_hash: String,
    request_digest: String,
    effect_hash: String,
    lifetime: qr_lifetime::QrLifetimeJson,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct MultipleRecipientReviewResponse<'a> {
    ok: bool,
    handle: String,
    profile: &'static str,
    review: FeeWarningReview<'a, MultipleRecipientReview>,
    review_hash: String,
    request_digest: String,
    effect_hash: String,
    lifetime: qr_lifetime::QrLifetimeJson,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct IndependentBatchReviewResponse<'a> {
    ok: bool,
    handle: String,
    profile: &'static str,
    review: IndependentBatchReviewJson<'a>,
    batch_digest: String,
    review_hash: String,
    lifetime: qr_lifetime::QrLifetimeJson,
}

impl SessionOwner {
    fn is_idle(&self) -> bool {
        matches!(self.state, SessionState::Idle) && self.scan_worker.strong_count() == 0
    }

    fn dispatch(&mut self, command: &Command, now: Instant) -> Result<Vec<u8>, StableError> {
        match command {
            Command::ScanFrame { handle, fragment } => self.scan_frame(handle, fragment, now),
            Command::Review { handle } => self.review(handle, now),
            Command::Cancel { handle } => self.cancel(handle, now),
            Command::Reset {} => {
                if matches!(self.state, SessionState::Round(_)) {
                    return Err(StableError::SessionPending);
                }
                self.state = SessionState::Idle;
                vault_api::reset_draft();
                serialize_json(&OkResponse { ok: true })
            }
        }
    }

    #[cfg(test)]
    fn open_public_fixture(
        &mut self,
        account_hex: &str,
        request_hex: &str,
        now: Instant,
    ) -> Result<Vec<u8>, StableError> {
        self.clear_expired(now);
        if !self.is_idle() || vault_api::has_draft(now) {
            return Err(StableError::SessionPending);
        }

        let account_bytes = Zeroizing::new(decode_hex(account_hex)?);
        let request_bytes = Zeroizing::new(decode_hex(request_hex)?);
        let Message::AccountExport(account_export) = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::Account.as_str(),
            &account_bytes,
        )
        .map_err(map_account_decode_error)?
        else {
            return Err(StableError::InvalidAccount);
        };
        let Message::SigningRequest(signing_request) = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::SignRequest.as_str(),
            &request_bytes,
        )
        .map_err(map_request_decode_error)?
        else {
            return Err(StableError::InvalidRequest);
        };
        if account_export.network != selected_network()
            || signing_request.network != selected_network()
        {
            return Err(StableError::WrongNetwork);
        }
        let account = SigningAccountContext::from_account_export(&account_export)
            .map_err(|_| StableError::InvalidAccount)?;
        let validated = validate_signing_request(
            Policy::exact(
                selected_network(),
                branch_admission::branch_for_pczts([signing_request.pczt()])
                    .map_err(validation_failure)?,
            ),
            &signing_request,
            account.account_context(),
        )
        .map_err(validation_failure)?;
        let handle = random_handle()?;
        let lifetime = qr_lifetime::QrLifetime::capture(SESSION_TIMEOUT)
            .map_err(|_| StableError::InternalError)?;
        self.state = SessionState::Reviewing(PendingSession {
            handle,
            lifetime,
            viewing_generation: 0,
            request: PendingRequest::Ordinary(validated),
        });
        self.review_for_handle(handle)
    }

    #[cfg(test)]
    fn scan_public_fixture(
        &mut self,
        account_hex: &str,
        now: Instant,
    ) -> Result<Vec<u8>, StableError> {
        self.clear_expired(now);
        if !self.is_idle() || vault_api::has_draft(now) {
            return Err(StableError::SessionPending);
        }

        let account_bytes = Zeroizing::new(decode_hex(account_hex)?);
        let Message::AccountExport(account_export) = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::Account.as_str(),
            &account_bytes,
        )
        .map_err(map_account_decode_error)?
        else {
            return Err(StableError::InvalidAccount);
        };
        if account_export.network != selected_network() {
            return Err(StableError::WrongNetwork);
        }
        let account = SigningAccountContext::from_account_export(&account_export)
            .map_err(|_| StableError::InvalidAccount)?;
        let handle = self.scan_begin_account(account, SigningProfile::Ordinary, 0, now)?;
        let lifetime = match &self.state {
            SessionState::Scanning(value) if value.handle == handle => value.lifetime,
            _ => return Err(StableError::InternalError),
        };
        serialize_json(&ScanBeginResponse {
            ok: true,
            handle: hex::encode(handle),
            status: "scanning",
            lifetime: lifetime.as_json(),
        })
    }

    fn scan_begin_account(
        &mut self,
        account: SigningAccountContext,
        profile: SigningProfile,
        viewing_generation: u64,
        now: Instant,
    ) -> Result<[u8; HANDLE_BYTES], StableError> {
        self.scan_begin_authority(ScanAuthority(account), profile, viewing_generation, now)
    }

    fn scan_begin_authority(
        &mut self,
        authority: ScanAuthority,
        profile: SigningProfile,
        viewing_generation: u64,
        now: Instant,
    ) -> Result<[u8; HANDLE_BYTES], StableError> {
        if !matches!(
            profile,
            SigningProfile::Ordinary
                | SigningProfile::MultipleRecipientV1
                | SigningProfile::IndependentTransactionBatchV1
        ) {
            return Err(StableError::InvalidRequest);
        }
        self.clear_expired(now);
        if !self.is_idle() || vault_api::has_draft(now) {
            return Err(StableError::SessionPending);
        }
        if authority.account().network() != selected_network() {
            return Err(StableError::WrongNetwork);
        }
        let handle = random_handle()?;
        let lifetime = qr_lifetime::QrLifetime::capture_at(now, SESSION_TIMEOUT)
            .map_err(|_| StableError::InternalError)?;
        let ur_type = match profile {
            SigningProfile::IndependentTransactionBatchV1 => {
                vault_protocol::UrMessageType::BatchRequest
            }
            SigningProfile::Ordinary | SigningProfile::MultipleRecipientV1 => {
                vault_protocol::UrMessageType::SignRequest
            }
        };
        let reassembler = if lifetime.deadline().is_some() {
            UrReassembler::new_for(ur_type)
        } else {
            UrReassembler::new_untimed_for(ur_type)
        };
        self.state = SessionState::Scanning(ScanningSession {
            handle,
            opened_at: now,
            lifetime,
            viewing_generation,
            authority,
            profile,
            reassembler,
        });
        Ok(handle)
    }

    fn scan_frame(
        &mut self,
        handle_hex: &str,
        fragment: &str,
        now: Instant,
    ) -> Result<Vec<u8>, StableError> {
        let handle = decode_handle(handle_hex)?;
        if self.is_expired(now) {
            self.state = SessionState::Idle;
            return Err(StableError::SessionExpired);
        }
        let SessionState::Scanning(scanning) = &self.state else {
            return Err(StableError::InvalidHandle);
        };
        if scanning.handle != handle {
            return Err(StableError::InvalidHandle);
        }
        let expected_type = match scanning.profile {
            SigningProfile::IndependentTransactionBatchV1 => {
                vault_protocol::UrMessageType::BatchRequest
            }
            SigningProfile::Ordinary | SigningProfile::MultipleRecipientV1 => {
                vault_protocol::UrMessageType::SignRequest
            }
        };
        if vault_protocol::ur_message_type(fragment) != expected_type {
            self.state = SessionState::Idle;
            return Err(
                if unsupported_request_status(fragment) == VaultNativeStatus::UnsupportedVersion {
                    StableError::UnsupportedVersion
                } else {
                    StableError::UnsupportedRequest
                },
            );
        }

        let SessionState::Scanning(mut scanning) =
            std::mem::replace(&mut self.state, SessionState::Idle)
        else {
            unreachable!("scanning state was checked above")
        };
        let elapsed = now.saturating_duration_since(scanning.opened_at);
        match scanning.reassembler.receive(fragment, elapsed) {
            Ok(ReceiveStatus::Incomplete {
                unique_fragments,
                expected_fragments,
            }) => {
                let lifetime = scanning.lifetime;
                self.state = SessionState::Scanning(scanning);
                serialize_json(&ScanProgressResponse {
                    ok: true,
                    handle: hex::encode(handle),
                    status: "incomplete",
                    unique_fragments,
                    expected_fragments,
                    lifetime: lifetime.as_json(),
                })
            }
            Ok(ReceiveStatus::Duplicate {
                unique_fragments,
                expected_fragments,
            }) => {
                let lifetime = scanning.lifetime;
                self.state = SessionState::Scanning(scanning);
                serialize_json(&ScanProgressResponse {
                    ok: true,
                    handle: hex::encode(handle),
                    status: "duplicate",
                    unique_fragments,
                    expected_fragments,
                    lifetime: lifetime.as_json(),
                })
            }
            Ok(ReceiveStatus::Complete(Message::SigningRequest(signing_request))) => {
                if signing_request.network != selected_network() {
                    return Err(StableError::WrongNetwork);
                }
                let request = match scanning.profile {
                    SigningProfile::Ordinary => PendingRequest::Ordinary(
                        validate_signing_request(
                            Policy::exact(
                                selected_network(),
                                branch_admission::branch_for_pczts([signing_request.pczt()])
                                    .map_err(validation_failure)?,
                            ),
                            &signing_request,
                            scanning.authority.account(),
                        )
                        .map_err(validation_failure)?,
                    ),
                    SigningProfile::MultipleRecipientV1 => PendingRequest::MultipleRecipient(
                        validate_multiple_recipient_signing_request(
                            MultipleRecipientPolicy::exact(
                                selected_network(),
                                branch_admission::branch_for_pczts([signing_request.pczt()])
                                    .map_err(validation_failure)?,
                            ),
                            &signing_request,
                            scanning.authority.account(),
                        )
                        .map_err(validation_failure)?,
                    ),
                    SigningProfile::IndependentTransactionBatchV1 => {
                        return Err(StableError::InvalidRequest);
                    }
                };
                self.state = SessionState::Reviewing(PendingSession {
                    handle,
                    lifetime: scanning.lifetime,
                    viewing_generation: scanning.viewing_generation,
                    request,
                });
                self.review_for_handle(handle)
            }
            Ok(ReceiveStatus::Complete(Message::IndependentBatchRequest(request))) => {
                if scanning.profile != SigningProfile::IndependentTransactionBatchV1
                    || request.network != selected_network()
                {
                    return Err(StableError::InvalidRequest);
                }
                let request = validate_independent_batch_request(
                    IndependentBatchPolicy::exact(
                        selected_network(),
                        branch_admission::branch_for_pczts(
                            request.items.iter().map(|item| item.pczt()),
                        )
                        .map_err(validation_failure)?,
                    ),
                    &request,
                    scanning.authority.signing_account(),
                )
                .map_err(independent_batch_validation_failure)?;
                if request
                    .response_projection(400)
                    .map_err(|_| StableError::TransportLimit)?
                    .fragment_count()
                    > display::MAX_SPEND_RESPONSE_FRAMES
                {
                    return Err(StableError::TransportLimit);
                }
                self.state = SessionState::Reviewing(PendingSession {
                    handle,
                    lifetime: scanning.lifetime,
                    viewing_generation: scanning.viewing_generation,
                    request: PendingRequest::IndependentBatch(request),
                });
                self.review_for_handle(handle)
            }
            Ok(ReceiveStatus::Complete(_)) => Err(StableError::UnsupportedRequest),
            Err(error) => Err(map_transport_error(error)),
        }
    }

    fn review(&mut self, handle_hex: &str, now: Instant) -> Result<Vec<u8>, StableError> {
        let handle = decode_handle(handle_hex)?;
        if self.is_expired(now) {
            self.state = SessionState::Idle;
            return Err(StableError::SessionExpired);
        }
        self.review_for_handle(handle)
    }

    fn cancel(&mut self, handle_hex: &str, now: Instant) -> Result<Vec<u8>, StableError> {
        let handle = decode_handle(handle_hex)?;
        self.cancel_handle(handle, now)?;
        serialize_json(&OkResponse { ok: true })
    }

    fn cancel_handle(
        &mut self,
        handle: [u8; HANDLE_BYTES],
        now: Instant,
    ) -> Result<(), StableError> {
        if self.active_handle() != Some(handle) {
            return Err(StableError::InvalidHandle);
        }
        if self.is_expired(now) {
            self.state = SessionState::Idle;
            return Err(StableError::SessionExpired);
        }
        self.state = SessionState::Idle;
        Ok(())
    }

    fn review_for_handle(&self, handle: [u8; HANDLE_BYTES]) -> Result<Vec<u8>, StableError> {
        let SessionState::Reviewing(pending) = &self.state else {
            return Err(StableError::InvalidHandle);
        };
        if pending.handle != handle {
            return Err(StableError::InvalidHandle);
        }
        match &pending.request {
            PendingRequest::Ordinary(request) => serialize_json(&ReviewResponse {
                ok: true,
                handle: hex::encode(pending.handle),
                review: FeeWarningReview {
                    source: request.review(),
                    fee_above_standard: request.review().fee_above_standard(),
                },
                review_hash: hex::encode(request.review_hash().as_bytes()),
                request_digest: hex::encode(request.request_digest().as_bytes()),
                effect_hash: hex::encode(request.effect_hash()),
                lifetime: pending.lifetime.as_json(),
            }),
            PendingRequest::MultipleRecipient(request) => {
                serialize_json(&MultipleRecipientReviewResponse {
                    ok: true,
                    handle: hex::encode(pending.handle),
                    profile: "multiple_recipient_v1",
                    review: FeeWarningReview {
                        source: request.review(),
                        fee_above_standard: request.review().fee_above_standard(),
                    },
                    review_hash: hex::encode(request.review_hash().as_bytes()),
                    request_digest: hex::encode(request.request_digest().as_bytes()),
                    effect_hash: hex::encode(request.effect_hash()),
                    lifetime: pending.lifetime.as_json(),
                })
            }
            PendingRequest::IndependentBatch(request) => {
                serialize_json(&IndependentBatchReviewResponse {
                    ok: true,
                    handle: hex::encode(pending.handle),
                    profile: "independent_transaction_batch_v1",
                    review: request.review().into(),
                    batch_digest: hex::encode(request.batch_digest().as_bytes()),
                    review_hash: hex::encode(request.review_hash()),
                    lifetime: pending.lifetime.as_json(),
                })
            }
        }
    }

    fn is_expired(&self, now: Instant) -> bool {
        match &self.state {
            SessionState::Idle => false,
            SessionState::Phrase(phrase) => {
                phrase.stage != phrase_api::PhraseStage::Revealed
                    && now.saturating_duration_since(phrase.opened_at) >= SESSION_TIMEOUT
            }
            SessionState::Address(address) => address.lifetime.is_expired_at(now),
            SessionState::UnifiedScan(unified) => unified.lifetime.is_expired_at(now),
            SessionState::Scanning(scanning) => scanning.lifetime.is_expired_at(now),
            SessionState::Receiving(value) => value.lifetime.is_expired_at(now),
            SessionState::Reviewing(pending) => pending.lifetime.is_expired_at(now),
            SessionState::Authorizing(pending) => pending.action_deadline <= now,
            SessionState::Signing(pending) => pending.action_deadline <= now,
            SessionState::Responded(pending) => pending.lifetime.is_expired_at(now),
            state if spend_api::is_spend_state(state) => spend_api::is_expired(state, now),
            state if export_api::is_export_state(state) => export_api::is_expired(state, now),
            SessionState::Round(_) => false,
            _ => false,
        }
    }

    fn clear_expired(&mut self, now: Instant) {
        if self.is_expired(now) {
            self.state = SessionState::Idle;
        }
    }

    fn active_handle(&self) -> Option<[u8; HANDLE_BYTES]> {
        match &self.state {
            SessionState::Idle => None,
            SessionState::Phrase(phrase) => Some(phrase.handle),
            SessionState::Address(address) => Some(address.handle),
            SessionState::UnifiedScan(unified) => Some(*unified.token),
            SessionState::Scanning(scanning) => Some(scanning.handle),
            SessionState::Receiving(value) => Some(value.handle),
            SessionState::Reviewing(pending) => Some(pending.handle),
            SessionState::Authorizing(pending) => Some(pending.handle),
            SessionState::Signing(pending) => Some(pending.handle),
            SessionState::Responded(pending) => Some(pending.handle),
            SessionState::Round(_) => None,
            state if spend_api::is_spend_state(state) => spend_api::active_handle(state),
            state if export_api::is_export_state(state) => export_api::active_handle(state),
            _ => None,
        }
    }
}

fn map_transport_error(error: vault_protocol::Error) -> StableError {
    use vault_protocol::Error;

    match error {
        Error::UnsupportedRequest | Error::UnsupportedMessageKind(_) | Error::InvalidUrType => {
            StableError::UnsupportedRequest
        }
        Error::ResourceLimit
        | Error::PcztTooLarge(_)
        | Error::EnvelopeTooLarge(_)
        | Error::UrFragmentTooLarge(_)
        | Error::FragmentDataLimit(_)
        | Error::FragmentCountLimit(_)
        | Error::SequenceNumberLimit(_)
        | Error::ClaimedMessageLength(_)
        | Error::UniqueFragmentLimit
        | Error::IngestAttemptLimit
        | Error::CumulativeByteLimit => StableError::TransportLimit,
        Error::SessionTimedOut => StableError::SessionExpired,
        Error::AccountCommitmentMismatch
        | Error::RequestDigestMismatch
        | Error::RequestBindingMismatch
        | Error::ReviewBindingMismatch
        | Error::BatchDigestMismatch
        | Error::BatchBindingMismatch
        | Error::BatchItemBindingMismatch(_) => StableError::BindingMismatch,
        _ => StableError::InvalidFragment,
    }
}

#[cfg(test)]
fn map_account_decode_error(error: vault_protocol::Error) -> StableError {
    match map_transport_error(error) {
        StableError::UnsupportedRequest => StableError::UnsupportedRequest,
        StableError::UnsupportedVersion => StableError::UnsupportedVersion,
        StableError::TransportLimit => StableError::TransportLimit,
        _ => StableError::InvalidAccount,
    }
}

#[cfg(test)]
fn map_request_decode_error(error: vault_protocol::Error) -> StableError {
    match map_transport_error(error) {
        StableError::UnsupportedRequest => StableError::UnsupportedRequest,
        StableError::UnsupportedVersion => StableError::UnsupportedVersion,
        StableError::TransportLimit => StableError::TransportLimit,
        _ => StableError::InvalidRequest,
    }
}

#[cfg(test)]
fn decode_hex(value: &str) -> Result<Vec<u8>, StableError> {
    if value.len() > MAX_INPUT_BYTES * 2 || !value.len().is_multiple_of(2) {
        return Err(StableError::InvalidHex);
    }
    hex::decode(value).map_err(|_| StableError::InvalidHex)
}

fn decode_handle(value: &str) -> Result<[u8; HANDLE_BYTES], StableError> {
    if value.len() != HANDLE_BYTES * 2 {
        return Err(StableError::InvalidHandle);
    }
    let bytes = hex::decode(value).map_err(|_| StableError::InvalidHandle)?;
    bytes.try_into().map_err(|_| StableError::InvalidHandle)
}

fn random_handle() -> Result<[u8; HANDLE_BYTES], StableError> {
    let mut handle = [0u8; HANDLE_BYTES];
    getrandom::fill(&mut handle).map_err(|_| StableError::InternalError)?;
    if handle == [0; HANDLE_BYTES] {
        getrandom::fill(&mut handle).map_err(|_| StableError::InternalError)?;
    }
    if handle == [0; HANDLE_BYTES] {
        return Err(StableError::InternalError);
    }
    Ok(handle)
}

fn serialize_json(value: &impl Serialize) -> Result<Vec<u8>, StableError> {
    let bytes = serde_json::to_vec(value).map_err(|_| StableError::InternalError)?;
    if bytes.len() > MAX_OUTPUT_BYTES {
        return Err(StableError::InternalError);
    }
    Ok(bytes)
}

fn error_json(error: StableError) -> Vec<u8> {
    serialize_json(&ErrorResponse {
        ok: false,
        error: error.code(),
    })
    .unwrap_or_else(|_| br#"{"ok":false,"error":"internal_error"}"#.to_vec())
}

fn parse_command(input: &[u8]) -> Result<Command, StableError> {
    if input.len() > MAX_INPUT_BYTES {
        return Err(StableError::InputTooLarge);
    }
    let text = std::str::from_utf8(input).map_err(|_| StableError::InvalidUtf8)?;
    serde_json::from_str(text).map_err(|_| StableError::InvalidJson)
}

#[cfg(test)]
fn dispatch_with_owner(owner: &mut SessionOwner, input: &[u8], now: Instant) -> Vec<u8> {
    parse_command(input)
        .and_then(|command| owner.dispatch(&command, now))
        .unwrap_or_else(error_json)
}

fn dispatch_bytes(input: &[u8], now: Instant) -> Vec<u8> {
    let result = (|| {
        // Bounded JSON parsing, QR reassembly, PCZT checks and review projection
        // all run without the process mutex. Only take/publication are fenced.
        let command = parse_command(input)?;
        if matches!(command, Command::Cancel { .. } | Command::Reset {})
            && viewing_api::cleanup_if_poisoned()
        {
            return Err(StableError::InternalError);
        }
        if let Command::ScanFrame { handle, fragment } = &command {
            let token = decode_handle(handle)?;
            let (claim, mut detached) =
                scan_worker::Claim::take(token, scan_worker::Kind::Legacy, now)
                    .map_err(scan_worker::stable_error)?;
            #[cfg(test)]
            scan_worker::before_validation();
            let computed = detached.scan_frame(handle, fragment, now);
            let state = std::mem::take(&mut detached.state);
            claim
                .publish(state, Instant::now())
                .map_err(scan_worker::stable_error)?;
            computed
        } else {
            native_api::with_owner(|owner| owner.dispatch(&command, now))
                .map_err(scan_worker::stable_error)?
        }
    })();
    result.unwrap_or_else(error_json)
}

/// An owned response allocated by Rust. Release it exactly once with
/// [`vault_mobile_free`].
#[repr(C)]
pub struct VaultMobileBuffer {
    pub data: *mut u8,
    pub len: usize,
}

impl VaultMobileBuffer {
    pub(crate) const fn empty() -> Self {
        Self {
            data: ptr::null_mut(),
            len: 0,
        }
    }
}

pub(crate) fn into_buffer(bytes: Vec<u8>) -> VaultMobileBuffer {
    let mut bytes = Zeroizing::new(bytes);
    if bytes.is_empty() || bytes.len() > MAX_OUTPUT_BYTES {
        bytes.zeroize();
        #[cfg(test)]
        tests::record_output_source_drop(bytes.is_empty());
        return VaultMobileBuffer::empty();
    }
    // Preserve an exact allocation. With spare capacity, copy into the final
    // allocation first so shrinking cannot release an unwiped source buffer.
    let mut boxed = if bytes.len() == bytes.capacity() {
        std::mem::take(&mut *bytes).into_boxed_slice()
    } else {
        Box::<[u8]>::from(bytes.as_slice())
    };
    bytes.zeroize();
    #[cfg(test)]
    tests::record_output_source_drop(bytes.is_empty());
    let buffer = VaultMobileBuffer {
        data: boxed.as_mut_ptr(),
        len: boxed.len(),
    };
    std::mem::forget(boxed);
    buffer
}

/// Dispatches one bounded UTF-8 JSON command through the shared owner.
///
/// # Safety
///
/// The caller must provide a valid, readable `input` region of exactly `len` bytes
/// for the entire call. The region must remain unchanged, including by other
/// threads, until this function returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_mobile_call(input: *const u8, len: usize) -> VaultMobileBuffer {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| {
        if len > MAX_INPUT_BYTES {
            return error_json(StableError::InputTooLarge);
        }
        if input.is_null() {
            return error_json(StableError::InvalidInput);
        }
        // SAFETY: The C ABI contract requires a valid, readable region of
        // `len` bytes that remains unchanged for this call, with no concurrent mutation.
        let input = unsafe { std::slice::from_raw_parts(input, len) };
        dispatch_bytes(input, Instant::now())
    }));
    into_buffer(result.unwrap_or_else(|_| error_json(StableError::InternalError)))
}

/// Zeroizes and releases an owned JSON or direct-native response.
///
/// # Safety
///
/// `buffer` must contain the original pointer and exact length returned by this
/// library. The allocation must not have been freed, and no other access may
/// occur concurrently with this call. No pointer into it may be used afterward.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_mobile_free(buffer: VaultMobileBuffer) {
    let _network_entry = crate::network_api::entry();
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if buffer.data.is_null() || buffer.len == 0 || buffer.len > MAX_OUTPUT_BYTES {
            return;
        }
        let slice = ptr::slice_from_raw_parts_mut(buffer.data, buffer.len);
        // SAFETY: The buffer was allocated by `into_buffer` and ownership is
        // transferred back exactly once by the C ABI contract.
        let mut boxed = unsafe { Box::from_raw(slice) };
        boxed.as_mut().zeroize();
    }));
}

#[cfg(target_os = "android")]
mod android {
    use super::*;
    use jni::{
        JNIEnv,
        objects::{JByteArray, JObject},
        sys::{jbyteArray, jint, jstring},
    };

    /// Returns the selected protocol `NetworkId` wire value.
    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_signerNetwork<'local>(
        _env: JNIEnv<'local>,
        _object: JObject<'local>,
    ) -> jint {
        vault_signer_network() as jint
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_supportedNetworkUpgradeName<
        'local,
    >(
        env: JNIEnv<'local>,
        _object: JObject<'local>,
    ) -> jstring {
        env.new_string(vault_core::SupportedConsensusBranch::latest().display_name())
            .map(|value| value.into_raw())
            .unwrap_or(std::ptr::null_mut())
    }

    pub(super) fn fixed_bytes<const N: usize>(
        env: &JNIEnv<'_>,
        array: &JByteArray<'_>,
    ) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
        if env
            .get_array_length(array)
            .map_err(|_| VaultNativeStatus::InvalidInput)? as usize
            != N
        {
            return Err(VaultNativeStatus::InvalidInput);
        }
        env.convert_byte_array(array)
            .map(Zeroizing::new)
            .map_err(|_| VaultNativeStatus::InvalidInput)
    }

    pub(super) fn native_token(
        env: &JNIEnv<'_>,
        array: &JByteArray<'_>,
    ) -> Result<VaultNativeToken, VaultNativeStatus> {
        let bytes = fixed_bytes::<HANDLE_BYTES>(env, array)?;
        Ok(VaultNativeToken {
            bytes: bytes
                .as_slice()
                .try_into()
                .map_err(|_| VaultNativeStatus::InvalidInput)?,
        })
    }

    pub(super) fn native_packet(
        env: &JNIEnv<'_>,
        status: VaultNativeStatus,
        payload: &[u8],
    ) -> Result<jbyteArray, VaultNativeStatus> {
        let mut packet = Zeroizing::new(Vec::with_capacity(4 + payload.len()));
        packet.extend_from_slice(&(status as u32).to_be_bytes());
        packet.extend_from_slice(payload);
        env.byte_array_from_slice(&packet)
            .map(|array| array.into_raw())
            .map_err(|_| VaultNativeStatus::Internal)
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_beginNativeOperation<'local>(
        env: JNIEnv<'local>,
        _object: JObject<'local>,
        binding: JByteArray<'local>,
    ) -> jbyteArray {
        let result = catch_unwind(AssertUnwindSafe(|| {
            let bytes = fixed_bytes::<128>(&env, &binding)?;
            let chunk = |offset| {
                bytes[offset..offset + 32]
                    .try_into()
                    .map_err(|_| VaultNativeStatus::InvalidInput)
            };
            Ok::<_, VaultNativeStatus>(vault_native_begin(VaultNativeBinding {
                handle: VaultNativeToken { bytes: chunk(0)? },
                request_digest: chunk(32)?,
                review_hash: chunk(64)?,
                effect_hash: chunk(96)?,
            }))
        }));
        let result = match result {
            Ok(Ok(result)) => result,
            Ok(Err(status)) => VaultNativeLeaseResult {
                status,
                lease: VaultNativeToken { bytes: [0; 32] },
            },
            Err(_) => VaultNativeLeaseResult {
                status: VaultNativeStatus::Internal,
                lease: VaultNativeToken { bytes: [0; 32] },
            },
        };
        native_packet(&env, result.status, &result.lease.bytes).unwrap_or_else(|_| {
            if result.status == VaultNativeStatus::Ok {
                let _ = vault_native_abort(result.lease, 3);
            }
            ptr::null_mut()
        })
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_beginIndependentBatchOperation<
        'local,
    >(
        env: JNIEnv<'local>,
        _object: JObject<'local>,
        binding: JByteArray<'local>,
    ) -> jbyteArray {
        let result = catch_unwind(AssertUnwindSafe(|| {
            let bytes = fixed_bytes::<96>(&env, &binding)?;
            let chunk = |offset| {
                bytes[offset..offset + 32]
                    .try_into()
                    .map_err(|_| VaultNativeStatus::InvalidInput)
            };
            Ok::<_, VaultNativeStatus>(vault_native_begin_independent_batch(
                VaultNativeBatchBinding {
                    handle: VaultNativeToken { bytes: chunk(0)? },
                    batch_digest: chunk(32)?,
                    review_hash: chunk(64)?,
                },
            ))
        }));
        let result = match result {
            Ok(Ok(result)) => result,
            Ok(Err(status)) => VaultNativeLeaseResult::failure(status),
            Err(_) => VaultNativeLeaseResult::failure(VaultNativeStatus::Internal),
        };
        native_packet(&env, result.status, &result.lease.bytes).unwrap_or_else(|_| {
            if result.status == VaultNativeStatus::Ok {
                let _ = vault_native_abort(result.lease, 3);
            }
            ptr::null_mut()
        })
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_nativeOperationStatus<'local>(
        env: JNIEnv<'local>,
        _object: JObject<'local>,
        lease: JByteArray<'local>,
    ) -> jint {
        catch_unwind(AssertUnwindSafe(|| {
            native_token(&env, &lease)
                .map(|lease| vault_native_status(lease))
                .unwrap_or_else(|status| status)
        }))
        .unwrap_or(VaultNativeStatus::Internal) as jint
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_rollbackNativeOperation<'local>(
        env: JNIEnv<'local>,
        _object: JObject<'local>,
        lease: JByteArray<'local>,
    ) -> jbyteArray {
        catch_unwind(AssertUnwindSafe(|| {
            let result = native_token(&env, &lease)
                .map(|lease| vault_native_rollback(lease))
                .unwrap_or_else(VaultNativeRollbackResult::failure);
            let mut payload = [0u8; 8];
            payload[..4].copy_from_slice(&result.lifetime_kind.to_be_bytes());
            payload[4..].copy_from_slice(&result.remaining_ms.to_be_bytes());
            native_packet(&env, result.status, &payload).unwrap_or(ptr::null_mut())
        }))
        .unwrap_or(ptr::null_mut())
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_abortNativeOperation<'local>(
        env: JNIEnv<'local>,
        _object: JObject<'local>,
        lease: JByteArray<'local>,
        reason: jint,
    ) -> jint {
        catch_unwind(AssertUnwindSafe(|| {
            native_token(&env, &lease)
                .map(|lease| vault_native_abort(lease, reason as u32))
                .unwrap_or_else(|status| status)
        }))
        .unwrap_or(VaultNativeStatus::Internal) as jint
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_finishNativeOperation<'local>(
        env: JNIEnv<'local>,
        _object: JObject<'local>,
        lease: JByteArray<'local>,
        authenticated: JByteArray<'local>,
    ) -> jbyteArray {
        let mut accepted_lease = None;
        let result = catch_unwind(AssertUnwindSafe(|| {
            let lease = native_token(&env, &lease)?;
            accepted_lease = Some(lease);
            let length = env
                .get_array_length(&authenticated)
                .map_err(|_| VaultNativeStatus::InvalidInput)? as usize;
            if length != vault_core::native_vault::PAYLOAD_BYTES {
                return Err(VaultNativeStatus::InvalidInput);
            }
            let bytes = Zeroizing::new(
                env.convert_byte_array(&authenticated)
                    .map_err(|_| VaultNativeStatus::InvalidInput)?,
            );
            native_api::finish_guarded(lease, bytes)
        }));
        if !matches!(result, Ok(Ok(_)))
            && let Some(lease) = accepted_lease
        {
            let _ = vault_native_abort(lease, 3);
        }
        match result {
            Ok(Ok(response)) => native_packet(&env, VaultNativeStatus::Ok, &response),
            Ok(Err(status)) => native_packet(&env, status, &[]),
            Err(_) => native_packet(&env, VaultNativeStatus::Internal, &[]),
        }
        .unwrap_or(ptr::null_mut())
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_call<'local>(
        env: JNIEnv<'local>,
        _object: JObject<'local>,
        payload: JByteArray<'local>,
    ) -> jbyteArray {
        let result = catch_unwind(AssertUnwindSafe(|| {
            let length = env
                .get_array_length(&payload)
                .map_err(|_| StableError::InvalidInput)? as usize;
            let response = Zeroizing::new(if length > MAX_INPUT_BYTES {
                error_json(StableError::InputTooLarge)
            } else {
                let bytes = Zeroizing::new(
                    env.convert_byte_array(&payload)
                        .map_err(|_| StableError::InvalidInput)?,
                );
                dispatch_bytes(&bytes, Instant::now())
            });
            env.byte_array_from_slice(&response)
                .map(|array| array.into_raw())
                .map_err(|_| StableError::InternalError)
        }));
        match result {
            Ok(Ok(array)) => array,
            Ok(Err(_)) | Err(_) => {
                let response = Zeroizing::new(error_json(StableError::InternalError));
                env.byte_array_from_slice(&response)
                    .map(|array| array.into_raw())
                    .unwrap_or(ptr::null_mut())
            }
        }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn request_refusal_codes_preserve_account_network_policy_and_format_causes() {
        use vault_core::Error;
        for (error, expected, channel) in [
            (
                Error::AccountCommitmentMismatch,
                VaultNativeStatus::BindingMismatch,
                "binding_mismatch",
            ),
            (
                Error::SeedDoesNotMatchAccount,
                VaultNativeStatus::BindingMismatch,
                "binding_mismatch",
            ),
            (
                Error::NetworkMismatch,
                VaultNativeStatus::NetworkMismatch,
                "wrong_network",
            ),
            (
                Error::PcztTooLarge,
                VaultNativeStatus::ResourceLimit,
                "transport_limit",
            ),
            (
                Error::UnsupportedSapling,
                VaultNativeStatus::UnsupportedSapling,
                "unsupported_address",
            ),
            (
                Error::ConsensusBranchExpiry,
                VaultNativeStatus::ConsensusBranchExpiry,
                "consensus_branch_expiry",
            ),
            (
                Error::ResourceLimit,
                VaultNativeStatus::ResourceLimit,
                "transport_limit",
            ),
            (
                Error::InvalidHeader,
                VaultNativeStatus::InvalidInput,
                "invalid_input",
            ),
            (
                Error::Signing("public fixture".into()),
                VaultNativeStatus::SigningFailed,
                "signing_failed",
            ),
        ] {
            let actual = validation_status(error);
            assert_eq!(actual, expected);
            assert_eq!(stable_validation_status(actual).code(), channel);
        }
    }

    #[test]
    fn batch_refusal_keeps_wrapped_account_and_policy_causes() {
        use vault_core::{Error, independent_batch::IndependentBatchError};
        for (error, expected) in [
            (
                IndependentBatchError::Policy(Error::AccountCommitmentMismatch),
                VaultNativeStatus::BindingMismatch,
            ),
            (
                IndependentBatchError::Ordinary {
                    index: 1,
                    source: Error::NetworkMismatch,
                },
                VaultNativeStatus::NetworkMismatch,
            ),
            (
                IndependentBatchError::Ordinary {
                    index: 0,
                    source: Error::UnsupportedSapling,
                },
                VaultNativeStatus::UnsupportedSapling,
            ),
            (
                IndependentBatchError::Ordinary {
                    index: 0,
                    source: Error::PcztTooLarge,
                },
                VaultNativeStatus::ResourceLimit,
            ),
            (
                IndependentBatchError::Ordinary {
                    index: 0,
                    source: Error::ResourceLimit,
                },
                VaultNativeStatus::ResourceLimit,
            ),
            (
                IndependentBatchError::ItemBinding(0),
                VaultNativeStatus::BindingMismatch,
            ),
            (
                IndependentBatchError::Protocol("public malformed request".into()),
                VaultNativeStatus::InvalidInput,
            ),
        ] {
            assert_eq!(independent_batch_validation_status(error), expected);
        }
    }

    thread_local! {
        static OUTPUT_SOURCE_DROPS: std::cell::Cell<(usize, usize)> = const {
            std::cell::Cell::new((0, 0))
        };
    }

    pub(super) fn record_output_source_drop(cleared: bool) {
        OUTPUT_SOURCE_DROPS.with(|counts| {
            let (drops, uncleared) = counts.get();
            counts.set((drops + 1, uncleared + usize::from(!cleared)));
        });
    }

    #[test]
    fn oversized_known_frame_is_classified_then_rejected_at_native_intake() {
        let _global = crate::global_c_abi_test_guard();
        let header = format!(
            "ur:{}/",
            vault_protocol::UrMessageType::SignRequest.as_str()
        );
        let frame = [
            header.as_bytes(),
            &[0xff; vault_protocol::MAX_UR_FRAGMENT_BYTES],
        ]
        .concat();
        // SAFETY: The owned input remains readable throughout each call.
        unsafe {
            assert_eq!(
                super::vault_ur_message_type(frame.as_ptr(), frame.len()),
                vault_protocol::UrMessageType::SignRequest as u32
            );
            assert_eq!(
                super::vault_unified_scan_adopt_spend(
                    super::VaultNativeToken { bytes: [0; 32] },
                    frame.as_ptr(),
                    frame.len()
                )
                .status,
                super::VaultNativeStatus::ResourceLimit
            );
        }
    }

    #[test]
    fn owned_output_source_is_erased_before_spare_capacity_is_released() {
        let mut source = Vec::with_capacity(128);
        source.extend_from_slice(&[0x53; 32]);
        let original = source.as_ptr();
        OUTPUT_SOURCE_DROPS.with(|counts| counts.set((0, 0)));
        let output = into_buffer(source);
        assert_eq!(output.len, 32);
        // The original allocation must remain owned until the exact box exists.
        assert_ne!(output.data.cast_const(), original);
        // SAFETY: This is the live allocation returned by into_buffer above.
        assert_eq!(
            unsafe { std::slice::from_raw_parts(output.data, output.len) },
            &[0x53; 32]
        );
        OUTPUT_SOURCE_DROPS.with(|counts| assert_eq!(counts.get(), (1, 0)));
        // SAFETY: The unchanged allocation is returned exactly once.
        unsafe { vault_mobile_free(output) };
    }

    #[test]
    fn owned_output_source_is_erased_when_output_is_rejected() {
        for source in [Vec::with_capacity(64), vec![0x53; MAX_OUTPUT_BYTES + 1]] {
            OUTPUT_SOURCE_DROPS.with(|counts| counts.set((0, 0)));
            let output = into_buffer(source);
            assert!(output.data.is_null());
            assert_eq!(output.len, 0);
            OUTPUT_SOURCE_DROPS.with(|counts| assert_eq!(counts.get(), (1, 0)));
        }
    }

    #[test]
    fn owned_output_exact_allocation_is_transferred_without_copying() {
        let source = vec![0x53; 32];
        assert_eq!(source.len(), source.capacity());
        let original = source.as_ptr();
        let output = into_buffer(source);
        assert_eq!(output.data.cast_const(), original);
        assert_eq!(output.len, 32);
        // SAFETY: The unchanged allocation is returned exactly once.
        unsafe { vault_mobile_free(output) };
    }
    use super::*;
    use serde_json::{Value, json};
    use std::{
        sync::{Arc, Barrier},
        thread,
    };
    use vault_core::native_vault::{VaultDraft, WORD_COUNT};
    use vault_protocol::{
        AccountCommitment, AccountExport, MAX_FRAGMENT_DATA_BYTES, MAX_INGEST_ATTEMPTS,
        MAX_PCZT_BYTES, Message, RequestId, SigningRequest, UrFragmentEncoder, encode_ur_fragments,
    };

    const ACCOUNT: &[u8] = include_bytes!("../../../fixtures/ordinary-send/account-export.cbor");
    const REQUEST: &[u8] = include_bytes!("../../../fixtures/ordinary-send/request.cbor");
    const RESPONSE: &[u8] = include_bytes!("../../../fixtures/native-vault/response-display.cbor");

    #[test]
    fn runtime_network_defaults_to_mainnet() {
        let _guard = global_c_abi_test_guard();
        assert_eq!(vault_signer_network(), NetworkId::Mainnet as u32);
    }

    fn account_for(network: NetworkId) -> AccountExport {
        let mut words = [0; WORD_COUNT];
        words[23] = 102;
        let draft = VaultDraft::restore_for_network(&words, network).unwrap();
        let answers = Zeroizing::new(
            draft
                .confirmation_positions()
                .map(|position| words[position as usize]),
        );
        draft
            .confirm(answers.as_slice())
            .unwrap()
            .account_export()
            .unwrap()
    }

    #[test]
    fn all_profile_admission_keeps_the_build_selected_account_network() {
        let _process_owner = crate::global_c_abi_test_guard();
        let foreign = match selected_network() {
            NetworkId::Mainnet => NetworkId::Testnet,
            NetworkId::Testnet => NetworkId::Mainnet,
        };
        for profile in [
            SigningProfile::Ordinary,
            SigningProfile::MultipleRecipientV1,
            SigningProfile::IndependentTransactionBatchV1,
        ] {
            let export = account_for(selected_network());
            let context = SigningAccountContext::from_account_export(&export).unwrap();
            let mut owner = SessionOwner::default();
            owner
                .scan_begin_account(context, profile, 0, Instant::now())
                .unwrap();
            let export = account_for(foreign);
            let context = SigningAccountContext::from_account_export(&export).unwrap();
            let mut owner = SessionOwner::default();
            assert!(matches!(
                owner.scan_begin_account(context, profile, 0, Instant::now()),
                Err(StableError::WrongNetwork)
            ));
            assert!(matches!(owner.state, SessionState::Idle));
        }
    }

    #[test]
    fn current_scan_profiles_preserve_the_unsupported_sapling_reason() {
        assert!(matches!(
            validation_failure(vault_core::Error::UnsupportedSapling),
            StableError::UnsupportedAddress
        ));
        assert!(matches!(
            independent_batch_validation_failure(
                vault_core::independent_batch::IndependentBatchError::Ordinary {
                    index: 1,
                    source: vault_core::Error::UnsupportedSapling,
                },
            ),
            StableError::UnsupportedAddress
        ));
    }

    #[test]
    fn selected_network_abi_and_ordinary_admission_are_bound_together() {
        let _process_owner = crate::global_c_abi_test_guard();
        assert_eq!(vault_signer_network(), selected_network() as u32);
        let account = account_for(selected_network());
        let selected_request = SigningRequest::new(
            RequestId::new([0x21; 32]),
            selected_network(),
            account.account_commitment,
            vec![1],
        )
        .unwrap();
        let mut owner = SessionOwner::default();
        assert!(matches!(
            owner.open_public_fixture(
                &hex::encode(Message::AccountExport(account.clone()).encode().unwrap()),
                &hex::encode(Message::SigningRequest(selected_request).encode().unwrap()),
                Instant::now(),
            ),
            Err(StableError::InvalidInput)
        ));

        let foreign = match selected_network() {
            NetworkId::Mainnet => NetworkId::Testnet,
            NetworkId::Testnet => NetworkId::Mainnet,
        };
        let foreign_request = SigningRequest::new(
            RequestId::new([0x22; 32]),
            foreign,
            account.account_commitment,
            vec![1],
        )
        .unwrap();
        assert!(matches!(
            owner.open_public_fixture(
                &hex::encode(Message::AccountExport(account).encode().unwrap()),
                &hex::encode(Message::SigningRequest(foreign_request).encode().unwrap()),
                Instant::now(),
            ),
            Err(StableError::WrongNetwork)
        ));
    }

    /// Mainnet has no checked-in ordinary pair. The host builder derives the
    /// public BIP39 vault account and an ordinary request with the same
    /// transaction policy and values as the frozen testnet native-vault pair,
    /// once per test run. Frozen testnet goldens are not rewritten.
    pub(crate) fn mainnet_vault_wires() -> &'static (Vec<u8>, Vec<u8>) {
        static WIRES: OnceLock<(Vec<u8>, Vec<u8>)> = OnceLock::new();
        WIRES.get_or_init(|| {
            let account = account_for(NetworkId::Mainnet);
            let fixture =
                vault_test_host::fixture::build_vault_fixture_for_network(NetworkId::Mainnet)
                    .unwrap();
            assert_eq!(account.canonical_ufvk, fixture.account_ufvk);
            let request = SigningRequest::new(
                RequestId::new([0x6d; 32]),
                NetworkId::Mainnet,
                account.account_commitment,
                fixture.signer_pczt,
            )
            .unwrap();
            (
                Message::AccountExport(account).encode().unwrap(),
                Message::SigningRequest(request).encode().unwrap(),
            )
        })
    }

    /// The public native-vault account export and ordinary request for this
    /// build's network: the frozen checked-in testnet pair, or the mainnet pair
    /// above. Module tests use it wherever the network is not under test.
    pub(crate) fn selected_vault_wires() -> &'static (Vec<u8>, Vec<u8>) {
        static WIRES: OnceLock<(Vec<u8>, Vec<u8>)> = OnceLock::new();
        WIRES.get_or_init(|| match selected_network() {
            NetworkId::Testnet => (
                include_bytes!("../../../fixtures/native-vault/account-export.cbor").to_vec(),
                include_bytes!("../../../fixtures/native-vault/request.cbor").to_vec(),
            ),
            NetworkId::Mainnet => mainnet_vault_wires().clone(),
        })
    }

    /// Ordinary account/request used by the scan and owner lifecycle tests:
    /// the frozen raw-seed testnet pair, or the mainnet pair above.
    fn account() -> &'static [u8] {
        match selected_network() {
            NetworkId::Testnet => ACCOUNT,
            NetworkId::Mainnet => &mainnet_vault_wires().0,
        }
    }

    fn request() -> &'static [u8] {
        match selected_network() {
            NetworkId::Testnet => REQUEST,
            NetworkId::Mainnet => &mainnet_vault_wires().1,
        }
    }

    fn call(owner: &mut SessionOwner, value: Value, now: Instant) -> Value {
        serde_json::from_slice(&dispatch_with_owner(
            owner,
            &serde_json::to_vec(&value).unwrap(),
            now,
        ))
        .unwrap()
    }

    fn open(owner: &mut SessionOwner, now: Instant) -> Value {
        open_with(owner, &hex::encode(account()), &hex::encode(request()), now)
    }

    fn open_with(owner: &mut SessionOwner, account: &str, request: &str, now: Instant) -> Value {
        serde_json::from_slice(
            &owner
                .open_public_fixture(account, request, now)
                .unwrap_or_else(error_json),
        )
        .unwrap()
    }

    fn scan_begin(owner: &mut SessionOwner, now: Instant) -> Value {
        serde_json::from_slice(
            &owner
                .scan_public_fixture(&hex::encode(account()), now)
                .unwrap_or_else(error_json),
        )
        .unwrap()
    }

    #[test]
    fn scan_begin_projects_timed_lifetime_with_camel_case_field() {
        let _guard = lock_process_owner_for_test();
        assert_eq!(
            vault_qr_lifetime_policy_set(qr_lifetime::QR_LIFETIME_TIMED).status,
            VaultNativeStatus::Ok,
        );
        let mut owner = SessionOwner::default();
        let begun = scan_begin(&mut owner, Instant::now());
        let lifetime = begun["lifetime"].as_object().unwrap();
        assert_eq!(lifetime.len(), 2);
        assert_eq!(lifetime["kind"], "timed");
        assert!(lifetime["remainingMs"].as_u64().unwrap() > 0);
        assert!(!lifetime.contains_key("remaining_ms"));
    }

    fn request_fragments() -> Vec<String> {
        encode_ur_fragments(
            &Message::decode_for_ur_type(UrMessageType::SignRequest.as_str(), request()).unwrap(),
        )
        .unwrap()
    }

    fn scan_frame(owner: &mut SessionOwner, handle: &Value, fragment: &str, now: Instant) -> Value {
        call(
            owner,
            json!({
                "op": "scanframe",
                "handle": handle,
                "fragment": fragment,
            }),
            now,
        )
    }

    fn scan_message(owner: &mut SessionOwner, message: Message, now: Instant) -> (Value, Value) {
        let begun = scan_begin(owner, now);
        let mut result = Value::Null;
        for (index, fragment) in encode_ur_fragments(&message).unwrap().iter().enumerate() {
            result = scan_frame(
                owner,
                &begun["handle"],
                fragment,
                now + Duration::from_millis(index as u64 + 1),
            );
        }
        (begun, result)
    }

    #[test]
    fn direct_open_preserves_nu7_expiry_failure_and_allows_a_fresh_request() {
        let _guard = lock_process_owner_for_test();
        let account = account_for(selected_network());
        let fixture =
            vault_test_host::fixture::build_vault_nu7_fixture_for_network(selected_network())
                .unwrap();
        assert_eq!(account.canonical_ufvk, fixture.account_ufvk);
        let pczt =
            pczt::v2::Pczt::try_from(pczt::Pczt::parse(&fixture.signer_pczt).unwrap()).unwrap();
        let mut invalid = serde_json::to_value(pczt).unwrap();
        // Negative mutation only: expiry 1 precedes NU7 on either network.
        invalid["global"]["expiry_height"] = 1.into();
        let invalid = serde_json::from_value::<pczt::v2::Pczt>(invalid)
            .unwrap()
            .serialize();
        let make_request = |tag, bytes| {
            Message::SigningRequest(
                SigningRequest::new(
                    RequestId::new([tag; 32]),
                    selected_network(),
                    account.account_commitment,
                    bytes,
                )
                .unwrap(),
            )
            .encode()
            .unwrap()
        };
        let mut owner = SessionOwner::default();
        let now = Instant::now();
        let account_hex = hex::encode(Message::AccountExport(account.clone()).encode().unwrap());
        let rejected = open_with(
            &mut owner,
            &account_hex,
            &hex::encode(make_request(0x7b, invalid)),
            now,
        );
        assert_eq!(
            rejected,
            json!({"ok": false, "error": "consensus_branch_expiry"})
        );
        assert!(matches!(owner.state, SessionState::Idle));

        let accepted = open_with(
            &mut owner,
            &account_hex,
            &hex::encode(make_request(0x7c, fixture.signer_pczt)),
            now,
        );
        assert_eq!(accepted["ok"], true);
        assert_eq!(
            accepted["review"]["consensus_branch_id"],
            u32::from(vault_core::SupportedConsensusBranch::Nu7),
        );
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "cancel", "handle": accepted["handle"]}),
                now
            ),
            json!({"ok": true}),
        );
        assert!(matches!(owner.state, SessionState::Idle));
    }

    #[test]
    fn frozen_request_opens_and_reviews_without_signing() {
        let _process_owner = crate::global_c_abi_test_guard();
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let opened = open(&mut owner, now);
        assert_eq!(opened["ok"], true);
        assert_eq!(
            opened["review"]["network"],
            match selected_network() {
                NetworkId::Mainnet => "mainnet",
                NetworkId::Testnet => "testnet",
            },
        );
        assert_eq!(opened["review"]["pool"], "ironwood");
        assert_eq!(opened["review"]["external"]["amount_zat"], 200_000);
        assert_eq!(opened["review"]["change"]["amount_zat"], 790_000);
        assert_eq!(opened["review"]["fee_zat"], 10_000);
        assert_eq!(opened["handle"].as_str().unwrap().len(), HANDLE_BYTES * 2);
        assert_eq!(opened["reviewHash"].as_str().unwrap().len(), 64);
        assert_eq!(opened["requestDigest"].as_str().unwrap().len(), 64);
        assert_eq!(opened["effectHash"].as_str().unwrap().len(), 64);

        let reviewed = call(
            &mut owner,
            json!({"op": "review", "handle": opened["handle"]}),
            now + Duration::from_secs(1),
        );
        assert_eq!(reviewed, opened);
    }

    #[test]
    fn frozen_request_scans_reordered_into_the_existing_review_contract() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let begun = scan_begin(&mut owner, now);
        assert_eq!(begun["ok"], true);
        assert_eq!(begun["status"], "scanning");
        assert_eq!(begun["handle"].as_str().unwrap().len(), HANDLE_BYTES * 2);

        let mut fragments = request_fragments();
        fragments.reverse();
        let mut scanned = Value::Null;
        for (index, fragment) in fragments.iter().enumerate() {
            scanned = scan_frame(
                &mut owner,
                &begun["handle"],
                fragment,
                now + Duration::from_millis(index as u64 + 1),
            );
        }
        assert_eq!(scanned["ok"], true);
        assert_eq!(scanned["handle"], begun["handle"]);
        assert_eq!(scanned["review"]["external"]["amount_zat"], 200_000);

        let mut direct_owner = SessionOwner::default();
        let direct = open(&mut direct_owner, now);
        for field in ["review", "reviewHash", "requestDigest", "effectHash"] {
            assert_eq!(scanned[field], direct[field], "field {field}");
        }
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "review", "handle": begun["handle"]}),
                now + Duration::from_secs(1),
            ),
            scanned
        );
    }

    #[test]
    fn duplicate_frames_report_bounded_progress_without_advancing_unique_count() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let begun = scan_begin(&mut owner, now);
        let fragments = request_fragments();
        assert!(fragments.len() > 1);
        let first = scan_frame(&mut owner, &begun["handle"], &fragments[0], now);
        assert_eq!(first["status"], "incomplete");
        assert_eq!(first["uniqueFragments"], 1);
        let duplicate = scan_frame(
            &mut owner,
            &begun["handle"],
            &fragments[0],
            now + Duration::from_millis(1),
        );
        assert_eq!(duplicate["status"], "duplicate");
        assert_eq!(duplicate["uniqueFragments"], 1);
        assert_eq!(duplicate["expectedFragments"], first["expectedFragments"]);
    }

    #[test]
    fn scan_and_review_share_one_owner_and_stale_handles_cannot_mutate_it() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let first = scan_begin(&mut owner, now);
        assert_eq!(
            scan_begin(&mut owner, now),
            json!({"ok": false, "error": "session_pending"})
        );
        assert_eq!(
            open(&mut owner, now),
            json!({"ok": false, "error": "session_pending"})
        );
        let wrong = Value::String("00".repeat(HANDLE_BYTES));
        assert_eq!(
            scan_frame(&mut owner, &wrong, &request_fragments()[0], now),
            json!({"ok": false, "error": "invalid_handle"})
        );
        assert_eq!(
            call(&mut owner, json!({"op": "cancel", "handle": wrong}), now,),
            json!({"ok": false, "error": "invalid_handle"})
        );
        assert_eq!(
            scan_frame(&mut owner, &first["handle"], &request_fragments()[0], now)["status"],
            "incomplete"
        );

        let old_handle = first["handle"].clone();
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "cancel", "handle": old_handle}),
                now,
            ),
            json!({"ok": true})
        );
        let (second, reviewed) = scan_message(
            &mut owner,
            Message::decode_for_ur_type(UrMessageType::SignRequest.as_str(), request()).unwrap(),
            now + Duration::from_secs(1),
        );
        assert_eq!(reviewed["ok"], true);
        assert_eq!(
            scan_frame(
                &mut owner,
                &first["handle"],
                &request_fragments()[0],
                now + Duration::from_secs(2),
            ),
            json!({"ok": false, "error": "invalid_handle"})
        );
        assert_eq!(
            scan_frame(
                &mut owner,
                &second["handle"],
                &request_fragments()[0],
                now + Duration::from_secs(2),
            ),
            json!({"ok": false, "error": "invalid_handle"})
        );
        let still_reviewable = call(
            &mut owner,
            json!({"op": "review", "handle": second["handle"]}),
            now + Duration::from_secs(2),
        );
        assert_eq!(still_reviewable, reviewed);
    }

    #[test]
    fn scan_deadline_starts_at_begin_and_is_not_extended_by_frames_or_completion() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let begun = scan_begin(&mut owner, now);
        let SessionState::Scanning(scanning) = &mut owner.state else {
            panic!("scanning request")
        };
        scanning
            .lifetime
            .set_deadline_for_test(now + SESSION_TIMEOUT);
        let fragments = request_fragments();
        assert_eq!(
            scan_frame(
                &mut owner,
                &begun["handle"],
                &fragments[0],
                now + SESSION_TIMEOUT - Duration::from_millis(1),
            )["status"],
            "incomplete"
        );
        assert_eq!(
            scan_frame(
                &mut owner,
                &begun["handle"],
                &fragments[1],
                now + SESSION_TIMEOUT,
            ),
            json!({"ok": false, "error": "session_expired"})
        );
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "review", "handle": begun["handle"]}),
                now + SESSION_TIMEOUT,
            ),
            json!({"ok": false, "error": "invalid_handle"})
        );

        let (second, reviewed) = scan_message(
            &mut owner,
            Message::decode_for_ur_type(UrMessageType::SignRequest.as_str(), request()).unwrap(),
            now + Duration::from_secs(1),
        );
        assert_eq!(reviewed["ok"], true);
        let SessionState::Reviewing(pending) = &mut owner.state else {
            panic!("reviewing request")
        };
        pending
            .lifetime
            .set_deadline_for_test(now + Duration::from_secs(1) + SESSION_TIMEOUT);
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "review", "handle": second["handle"]}),
                now + Duration::from_secs(1) + SESSION_TIMEOUT,
            ),
            json!({"ok": false, "error": "session_expired"})
        );
    }

    #[test]
    fn malformed_wrong_type_and_validation_failures_clear_the_scan() {
        let _process_owner = crate::global_c_abi_test_guard();
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let begun = scan_begin(&mut owner, now);
        assert_eq!(
            scan_frame(&mut owner, &begun["handle"], "not-a-ur", now),
            json!({"ok": false, "error": "unsupported_request"})
        );
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "review", "handle": begun["handle"]}),
                now,
            ),
            json!({"ok": false, "error": "invalid_handle"})
        );

        for (ur_type, bytes) in [
            (UrMessageType::Account, account()),
            (UrMessageType::SignResponse, RESPONSE),
        ] {
            let (begun, rejected) = scan_message(
                &mut owner,
                Message::decode_for_ur_type(ur_type.as_str(), bytes).unwrap(),
                now,
            );
            assert_eq!(
                rejected,
                json!({"ok": false, "error": "unsupported_request"})
            );
            assert_eq!(
                call(
                    &mut owner,
                    json!({"op": "review", "handle": begun["handle"]}),
                    now,
                ),
                json!({"ok": false, "error": "invalid_handle"})
            );
        }

        let current =
            Message::decode_for_ur_type(UrMessageType::SignRequest.as_str(), request()).unwrap();
        let Message::SigningRequest(current) = current else {
            panic!("current request fixture must decode as a signing request")
        };
        let foreign_network = match selected_network() {
            NetworkId::Mainnet => NetworkId::Testnet,
            NetworkId::Testnet => NetworkId::Mainnet,
        };
        let invalid_requests = [
            (
                SigningRequest::new(
                    RequestId::new([0xa1; 32]),
                    foreign_network,
                    current.account_commitment,
                    current.pczt().to_vec(),
                )
                .unwrap(),
                "wrong_network",
            ),
            (
                SigningRequest::new(
                    RequestId::new([0xa2; 32]),
                    selected_network(),
                    AccountCommitment::new([0xa3; 32]),
                    current.pczt().to_vec(),
                )
                .unwrap(),
                "binding_mismatch",
            ),
            (
                SigningRequest::new(
                    RequestId::new([0xa4; 32]),
                    selected_network(),
                    current.account_commitment,
                    vec![1],
                )
                .unwrap(),
                "invalid_input",
            ),
        ];
        for (request, expected_error) in invalid_requests {
            let (begun, rejected) = scan_message(&mut owner, Message::SigningRequest(request), now);
            assert_eq!(rejected, json!({"ok": false, "error": expected_error}));
            assert_eq!(
                call(
                    &mut owner,
                    json!({"op": "review", "handle": begun["handle"]}),
                    now,
                ),
                json!({"ok": false, "error": "invalid_handle"})
            );
        }
    }

    #[test]
    fn incorrect_note_commitment_clears_the_scan_after_structural_validation() {
        let _process_owner = crate::global_c_abi_test_guard();
        let Message::SigningRequest(current) =
            Message::decode_for_ur_type(UrMessageType::SignRequest.as_str(), request()).unwrap()
        else {
            panic!("current fixture must be a signing request")
        };
        let Message::AccountExport(export) =
            Message::decode_for_ur_type(UrMessageType::Account.as_str(), account()).unwrap()
        else {
            panic!("current fixture must be an account export")
        };
        let context = AccountContext::from_account_export(&export).unwrap();
        let policy = Policy::exact(
            selected_network(),
            branch_admission::branch_for_pczts([current.pczt()]).unwrap(),
        );
        let validated = validate_signing_request(policy, &current, &context).unwrap();
        let external_index = validated.review().external.action_index as usize;
        let mut resolved = pczt::Pczt::parse(current.pczt()).unwrap();
        resolved.resolve_fields().unwrap();
        let correct_cmx = resolved.ironwood().actions()[external_index]
            .output()
            .cmx()
            .as_ref()
            .unwrap();
        let wrong_cmx = *resolved
            .ironwood()
            .actions()
            .iter()
            .enumerate()
            .find(|(index, _)| *index != external_index)
            .unwrap()
            .1
            .output()
            .cmx()
            .as_ref()
            .unwrap();
        assert_ne!(*correct_cmx, wrong_cmx);
        // Reuse another action's valid field element, keeping the recipient,
        // value, note plaintext, account and network unchanged.
        let tampered_pczt = vault_test_host::fixture::inject_incorrect_note_commitment(
            current.pczt(),
            external_index,
            wrong_cmx,
        )
        .unwrap();
        let parsed = pczt::Pczt::parse(&tampered_pczt).unwrap();
        assert_eq!(parsed.serialize().unwrap(), tampered_pczt);
        let tampered = SigningRequest::new(
            RequestId::new([0xa5; 32]),
            selected_network(),
            current.account_commitment,
            tampered_pczt,
        )
        .unwrap();
        match validate_signing_request(policy, &tampered, &context) {
            Err(vault_core::Error::InvalidPczt(reason)) => {
                assert!(reason.contains("note commitment"), "{reason}");
            }
            _ => panic!("tampered request must fail the note commitment check"),
        }

        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let (begun, rejected) = scan_message(&mut owner, Message::SigningRequest(tampered), now);
        assert_eq!(rejected, json!({"ok": false, "error": "invalid_input"}));
        assert!(matches!(owner.state, SessionState::Idle));
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "review", "handle": begun["handle"]}),
                now,
            ),
            json!({"ok": false, "error": "invalid_handle"})
        );
    }

    #[test]
    fn wrong_type_with_a_foreign_handle_preserves_the_owned_scan() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let begun = scan_begin(&mut owner, now);
        let foreign_handle = hex::encode([0x55; 32]);

        assert_eq!(
            scan_frame(&mut owner, &json!(foreign_handle), "not-a-ur", now),
            json!({"ok": false, "error": "invalid_handle"})
        );

        let message =
            Message::decode_for_ur_type(UrMessageType::SignRequest.as_str(), request()).unwrap();
        let fragments = encode_ur_fragments(&message).unwrap();
        let mut result = Value::Null;
        for (index, fragment) in fragments.iter().enumerate() {
            result = scan_frame(
                &mut owner,
                &begun["handle"],
                fragment,
                now + Duration::from_millis(index as u64 + 1),
            );
        }
        assert_eq!(result["ok"], true);
    }

    #[test]
    fn transport_limits_clear_the_scan_and_bound_duplicate_ingest() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let begun = scan_begin(&mut owner, now);
        let oversized = format!(
            "ur:vv-sign-request/{}",
            "x".repeat(vault_protocol::MAX_UR_FRAGMENT_BYTES)
        );
        assert_eq!(
            scan_frame(&mut owner, &begun["handle"], &oversized, now),
            json!({"ok": false, "error": "transport_limit"})
        );

        let cumulative_message = Message::SigningRequest(
            SigningRequest::new(
                RequestId::new([7; 32]),
                NetworkId::Testnet,
                AccountCommitment::new([8; 32]),
                vec![9; MAX_PCZT_BYTES],
            )
            .unwrap(),
        );
        let cumulative_fragment =
            UrFragmentEncoder::new(&cumulative_message, MAX_FRAGMENT_DATA_BYTES)
                .unwrap()
                .next_fragment()
                .unwrap();
        let begun = scan_begin(&mut owner, now);
        let mut accepted = 0;
        loop {
            let result = scan_frame(&mut owner, &begun["handle"], &cumulative_fragment, now);
            if result["ok"] == true {
                accepted += 1;
                continue;
            }
            assert_eq!(result, json!({"ok": false, "error": "transport_limit"}));
            break;
        }
        assert!(accepted < MAX_INGEST_ATTEMPTS);

        let attempt_message = Message::SigningRequest(
            SigningRequest::new(
                RequestId::new([10; 32]),
                NetworkId::Testnet,
                AccountCommitment::new([11; 32]),
                vec![12; 3000],
            )
            .unwrap(),
        );
        let attempt_fragment = UrFragmentEncoder::new(&attempt_message, 32)
            .unwrap()
            .next_fragment()
            .unwrap();
        assert!(attempt_fragment.len() * MAX_INGEST_ATTEMPTS < 512 * 1024);
        let begun = scan_begin(&mut owner, now);
        for attempt in 0..MAX_INGEST_ATTEMPTS {
            let progress = scan_frame(&mut owner, &begun["handle"], &attempt_fragment, now);
            assert_eq!(progress["ok"], true, "attempt {attempt}: {progress}");
        }
        assert_eq!(
            scan_frame(&mut owner, &begun["handle"], &attempt_fragment, now),
            json!({"ok": false, "error": "transport_limit"})
        );
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "cancel", "handle": begun["handle"]}),
                now,
            ),
            json!({"ok": false, "error": "invalid_handle"})
        );
    }

    #[test]
    fn malformed_oversized_and_unknown_operations_fail_closed() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let malformed: Value =
            serde_json::from_slice(&dispatch_with_owner(&mut owner, br#"{"op":"open""#, now))
                .unwrap();
        assert_eq!(malformed, json!({"ok": false, "error": "invalid_json"}));

        let oversized = vec![b'x'; MAX_INPUT_BYTES + 1];
        let oversized: Value =
            serde_json::from_slice(&dispatch_with_owner(&mut owner, &oversized, now)).unwrap();
        assert_eq!(oversized, json!({"ok": false, "error": "input_too_large"}));

        let invalid_utf8: Value =
            serde_json::from_slice(&dispatch_with_owner(&mut owner, &[0xff], now)).unwrap();
        assert_eq!(invalid_utf8, json!({"ok": false, "error": "invalid_utf8"}));
        assert_eq!(
            call(
                &mut owner,
                json!({
                    "op": "open",
                    "account": "00",
                    "request": hex::encode(REQUEST),
                }),
                now,
            ),
            json!({"ok": false, "error": "invalid_json"})
        );
        assert_eq!(
            call(
                &mut owner,
                json!({
                    "op": "open",
                    "account": hex::encode(account()),
                    "request": "00",
                }),
                now,
            ),
            json!({"ok": false, "error": "invalid_json"})
        );

        for op in [
            "open",
            "scanbegin",
            "displayaccount",
            "sign",
            "authorize",
            "seed",
            "recover",
        ] {
            let rejected = call(&mut owner, json!({"op": op}), now);
            assert_eq!(rejected, json!({"ok": false, "error": "invalid_json"}));
        }

        for command in [
            json!({"op": "open", "account": hex::encode(account()), "request": hex::encode(request())}),
            json!({"op": "scanbegin", "account": hex::encode(account())}),
            json!({"op": "displayaccount", "account": hex::encode(account())}),
        ] {
            assert_eq!(
                call(&mut owner, command, now),
                json!({"ok": false, "error": "invalid_json"})
            );
            assert!(matches!(owner.state, SessionState::Idle));
        }

        for command in [
            json!({
                "op": "open",
                "account": hex::encode(ACCOUNT),
                "request": hex::encode(REQUEST),
                "unexpected": true,
            }),
            json!({
                "op": "review",
                "handle": "00".repeat(HANDLE_BYTES),
                "unexpected": true,
            }),
            json!({
                "op": "cancel",
                "handle": "00".repeat(HANDLE_BYTES),
                "unexpected": true,
            }),
            json!({
                "op": "scanbegin",
                "account": hex::encode(ACCOUNT),
                "unexpected": true,
            }),
            json!({
                "op": "scanframe",
                "handle": "00".repeat(HANDLE_BYTES),
                "fragment": "ur:vv-sign-request/example",
                "unexpected": true,
            }),
            json!({"op": "reset", "unexpected": true}),
        ] {
            assert_eq!(
                call(&mut owner, command, now),
                json!({"ok": false, "error": "invalid_json"})
            );
        }

        let duplicate_tag: Value = serde_json::from_slice(&dispatch_with_owner(
            &mut owner,
            br#"{"op":"reset","op":"reset"}"#,
            now,
        ))
        .unwrap();
        assert_eq!(duplicate_tag, json!({"ok": false, "error": "invalid_json"}));

        for duplicate_field in [
            format!(
                r#"{{"op":"scanbegin","account":"{}","account":"{}"}}"#,
                hex::encode(ACCOUNT),
                hex::encode(ACCOUNT)
            ),
            format!(
                r#"{{"op":"scanframe","handle":"{}","fragment":"x","fragment":"x"}}"#,
                "00".repeat(HANDLE_BYTES)
            ),
        ] {
            let rejected: Value = serde_json::from_slice(&dispatch_with_owner(
                &mut owner,
                duplicate_field.as_bytes(),
                now,
            ))
            .unwrap();
            assert_eq!(rejected, json!({"ok": false, "error": "invalid_json"}));
        }
    }

    #[test]
    fn duplicate_cancel_reset_and_wrong_handles_are_isolated() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let first = open(&mut owner, now);
        let handle = first["handle"].clone();
        assert_eq!(
            open(&mut owner, now + Duration::from_secs(1)),
            json!({"ok": false, "error": "session_pending"})
        );
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "review", "handle": "00".repeat(HANDLE_BYTES)}),
                now + Duration::from_secs(1),
            ),
            json!({"ok": false, "error": "invalid_handle"})
        );
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "cancel", "handle": handle}),
                now + Duration::from_secs(2),
            ),
            json!({"ok": true})
        );
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "review", "handle": first["handle"]}),
                now + Duration::from_secs(3),
            ),
            json!({"ok": false, "error": "invalid_handle"})
        );

        let second = open(&mut owner, now + Duration::from_secs(4));
        assert_eq!(second["ok"], true);
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "reset"}),
                now + Duration::from_secs(5)
            ),
            json!({"ok": true})
        );
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "review", "handle": second["handle"]}),
                now + Duration::from_secs(6),
            ),
            json!({"ok": false, "error": "invalid_handle"})
        );
    }

    #[test]
    fn expiry_invalidates_handle_and_allows_a_fresh_open() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let first = open(&mut owner, now);
        let SessionState::Reviewing(pending) = &mut owner.state else {
            panic!("reviewing request")
        };
        pending
            .lifetime
            .set_deadline_for_test(now + SESSION_TIMEOUT);
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "review", "handle": first["handle"]}),
                now + SESSION_TIMEOUT,
            ),
            json!({"ok": false, "error": "session_expired"})
        );
        let replacement = open(&mut owner, now + SESSION_TIMEOUT + Duration::from_secs(1));
        assert_eq!(replacement["ok"], true);
        assert_ne!(replacement["handle"], first["handle"]);
    }

    #[test]
    fn concurrent_open_race_accepts_exactly_one_request() {
        let owner = Arc::new(Mutex::new(SessionOwner::default()));
        let barrier = Arc::new(Barrier::new(3));
        let account = hex::encode(account());
        let request = hex::encode(request());
        let now = Instant::now();
        let workers = (0..2)
            .map(|_| {
                let owner = Arc::clone(&owner);
                let barrier = Arc::clone(&barrier);
                let account = account.clone();
                let request = request.clone();
                thread::spawn(move || {
                    barrier.wait();
                    let mut owner = owner.lock().unwrap();
                    open_with(&mut owner, &account, &request, now)
                })
            })
            .collect::<Vec<_>>();
        barrier.wait();
        let results = workers
            .into_iter()
            .map(|worker| worker.join().unwrap())
            .collect::<Vec<_>>();
        assert_eq!(
            results.iter().filter(|value| value["ok"] == true).count(),
            1
        );
        assert_eq!(
            results
                .iter()
                .filter(|value| value["error"] == "session_pending")
                .count(),
            1
        );
    }

    #[test]
    fn foreign_network_account_and_request_are_rejected_before_validation() {
        let _process_owner = crate::global_c_abi_test_guard();
        let Message::AccountExport(account) =
            Message::decode_for_ur_type(UrMessageType::Account.as_str(), account()).unwrap()
        else {
            panic!("wrong account fixture kind")
        };
        let Message::SigningRequest(request) =
            Message::decode_for_ur_type(UrMessageType::SignRequest.as_str(), request()).unwrap()
        else {
            panic!("wrong request fixture kind")
        };
        let foreign_network = match selected_network() {
            NetworkId::Mainnet => NetworkId::Testnet,
            NetworkId::Testnet => NetworkId::Mainnet,
        };
        let foreign_account = AccountExport::new(
            foreign_network,
            account.account_index,
            account.seed_fingerprint,
            account.canonical_ufvk,
        )
        .unwrap();
        let foreign_request = SigningRequest::new(
            RequestId::new(*request.request_id.as_bytes()),
            foreign_network,
            foreign_account.account_commitment,
            request.pczt().to_vec(),
        )
        .unwrap();
        let account_wire = Message::AccountExport(foreign_account).encode().unwrap();
        let request_wire = Message::SigningRequest(foreign_request).encode().unwrap();
        let mut owner = SessionOwner::default();
        let rejected = open_with(
            &mut owner,
            &hex::encode(account_wire),
            &hex::encode(request_wire),
            Instant::now(),
        );
        assert_eq!(rejected, json!({"ok": false, "error": "wrong_network"}));
    }

    #[test]
    fn c_abi_returns_owned_bounded_json_and_free_accepts_it() {
        let _process_owner = lock_process_owner_for_test();
        let reset = br#"{"op":"reset"}"#;
        // SAFETY: Test inputs remain readable for the duration of each call,
        // and every returned allocation is copied then freed exactly once.
        unsafe {
            let reset_buffer = vault_mobile_call(reset.as_ptr(), reset.len());
            assert!(!reset_buffer.data.is_null());
            assert!(reset_buffer.len <= MAX_OUTPUT_BYTES);
            let reset_json =
                std::slice::from_raw_parts(reset_buffer.data, reset_buffer.len).to_vec();
            assert_eq!(
                serde_json::from_slice::<Value>(&reset_json).unwrap(),
                json!({"ok": true})
            );
            vault_mobile_free(reset_buffer);

            let invalid = vault_mobile_call(ptr::null(), 0);
            let invalid_json = std::slice::from_raw_parts(invalid.data, invalid.len).to_vec();
            assert_eq!(
                serde_json::from_slice::<Value>(&invalid_json).unwrap(),
                json!({"ok": false, "error": "invalid_input"})
            );
            vault_mobile_free(invalid);

            let oversized = vault_mobile_call(reset.as_ptr(), MAX_INPUT_BYTES + 1);
            let oversized_json = std::slice::from_raw_parts(oversized.data, oversized.len).to_vec();
            assert_eq!(
                serde_json::from_slice::<Value>(&oversized_json).unwrap(),
                json!({"ok": false, "error": "input_too_large"})
            );
            vault_mobile_free(oversized);
        }
    }

    #[test]
    fn supported_network_upgrade_metadata_is_public_owned_and_read_only() {
        let _guard = lock_process_owner_for_test();
        let before = vault_network_state();
        let output = vault_supported_network_upgrade_name();
        assert!(!output.data.is_null() && output.len > 0 && output.len <= 80);
        // SAFETY: This is the unchanged live allocation returned above.
        let bytes = unsafe { std::slice::from_raw_parts(output.data, output.len) };
        assert_eq!(
            bytes,
            vault_core::SupportedConsensusBranch::latest()
                .display_name()
                .as_bytes()
        );
        assert!(bytes.iter().all(|byte| (32..=126).contains(byte)));
        // SAFETY: Return the exact allocation once; no borrow is used afterward.
        unsafe { vault_mobile_free(output) };
        let after = vault_network_state();
        assert_eq!(
            (before.status, before.network, before.epoch),
            (after.status, after.network, after.epoch)
        );
        assert_eq!(VaultNativeStatus::UnsupportedRequest as u32, 22);
        assert_eq!(VaultNativeStatus::UnsupportedVersion as u32, 23);
    }

    #[test]
    fn public_header_keeps_json_and_fixed_native_operations_separate() {
        let header = include_str!("../include/vault_mobile.h");
        for symbol in [
            "vault_mobile_call",
            "vault_mobile_free",
            "vault_supported_network_upgrade_name(",
            "vault_native_begin",
            "vault_native_status",
            "vault_native_abort",
            "vault_native_finish",
            "vault_ur_message_type(",
            "vault_request_profile(",
            "vault_native_begin_independent_batch(",
            "vault_custody_independent_batch_review(",
            "vault_custody_export_begin(",
            "vault_custody_export_finish(",
            "vault_custody_export_cancel(",
            "vault_custody_create_dice(",
            "vault_custody_dice_base_words(",
            "vault_custody_dice_append(",
            "vault_custody_dice_undo(",
            "vault_custody_dice_finish(",
            "vault_custody_complete_restore(",
            "vault_custody_network_status(",
            "vault_custody_render_account(",
            "vault_viewing_install_begin(",
            "vault_custody_viewing_install_prepare(",
            "vault_viewing_install_commit(",
            "vault_viewing_install_cancel(",
            "vault_viewing_invalidate(",
            "vault_viewing_status(",
            "vault_custody_round_scan_begin(",
            "vault_round_scan_frame(",
            "vault_round_scan_status(",
            "vault_round_camera_stopped(",
            "vault_round_acknowledge_hidden(",
            "vault_round_cancel_intake(",
            "vault_custody_round_review(",
            "vault_round_approve(",
            "vault_custody_round_finish(",
            "vault_round_redisplay(",
            "vault_round_mark_delivery_lost(",
            "vault_round_conceal_request(",
            "vault_round_terminal_cancel(",
            "vault_unified_scan_begin(",
            "vault_unified_scan_adopt_address(",
            "vault_unified_scan_adopt_round(",
            "vault_unified_scan_adopt_spend(",
        ] {
            assert!(header.contains(symbol));
        }
        assert!(!header.contains("vault_round_acknowledge_delivered("));
        let compact = header.split_whitespace().collect::<Vec<_>>().join(" ");
        assert!(compact.contains("vault_custody_spend_review(VaultNativeToken handle);"));
        assert!(compact.contains("vault_custody_begin_review_scan(void);"));
        assert!(compact.contains(
            "VaultDiceMutationResult vault_custody_dice_append(VaultNativeToken token, uint32_t face);"
        ));
        assert!(compact.contains(
            "vault_custody_verify_address(VaultNativeToken handle, const uint8_t *address, size_t address_len);"
        ));
        for forbidden in [
            "vault_mobile_sign",
            "vault_mobile_authorize",
            "vault_native_authorize",
            "vault_mobile_recover",
            "vault_mobile_seed",
            "vault_custody_export(",
            "vault_custody_export_tex_account_extension(",
            "vault_custody_export_pairing_context(",
            "vault_custody_render_tex_account_extension(",
            "vault_native_begin_linked_tex(",
            "vault_custody_linked_tex_review(",
            "vault_native_begin_transparent_operation(",
            "vault_custody_transparent_operation_review(",
            "vault_custody_begin_linked_tex_review_scan(",
            concat!("vault_custody_export_transparent_", "operation_account"),
            concat!("vault_custody_render_transparent_", "operation_account"),
            "vault_round_scan_begin(",
            "vault_round_finish(",
            "vault_custody_adoption_begin(",
            "vault_custody_adopt_network(",
            "vault_custody_adoption_verify(",
        ] {
            assert!(!header.to_ascii_lowercase().contains(forbidden));
        }
    }
}
