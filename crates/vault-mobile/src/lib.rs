//! Shared mobile request owner and separate JSON/direct-native boundaries.
//!
//! A fresh process starts on Mainnet. Network and binding refusals have
//! distinct wire codes so adapters can preserve the reason for a refusal.
//!
//! ```
//! use vault_mobile::{vault_signer_network, VaultNativeStatus};
//! assert_eq!(vault_signer_network(), 1);
//! assert_eq!(VaultNativeStatus::NetworkMismatch as u32, 11);
//! assert_eq!(VaultNativeStatus::BindingMismatch as u32, 3);
//! ```

#[cfg(all(
    feature = "native-test-isolation",
    not(all(target_os = "ios", target_abi = "sim"))
))]
compile_error!("native-test-isolation is restricted to the iOS Simulator test host");

// A combined release build can unify features through the fixture host
// even when the isolated mobile dependency graph is clean.
#[cfg(not(debug_assertions))]
const _: () = assert!(
    !vault_store::TEST_AUTHORIZATION_ENABLED,
    "vault-mobile cannot ship with test-authorization"
);

#[cfg(test)]
mod adapter_contracts;
mod address_api;

/// Contain panics before returning through C or JNI. Each export supplies
/// the denial, empty owner, or fault sentinel defined by its wire contract.
fn ffi_guard<T>(body: impl FnOnce() -> T, failure: impl FnOnce() -> T) -> T {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(body)).unwrap_or_else(|_| failure())
}

#[test]
fn panic_at_ffi_boundary_returns_the_selected_failure() {
    assert_eq!(
        ffi_guard(
            || panic!("synthetic ABI panic"),
            || VaultNativeStatus::Internal
        ),
        VaultNativeStatus::Internal
    );
}

mod branch_admission;
#[cfg(test)]
#[path = "../../test-support/current_account.rs"]
mod current_account;
#[cfg(test)]
#[path = "../../test-support/domain_capture.rs"]
mod domain_capture;

mod display;
mod experimental_policy;
mod export_api;
mod native_api;
mod one_time_policy;
mod phrase_api;
mod pq_transparent_api;
mod round_abi;
pub mod round_api;
#[cfg(all(test, any(target_arch = "aarch64", target_arch = "x86_64")))]
#[path = "../../test-support/secret_memory.rs"]
mod secret_memory;
mod spend_api;
mod storage;
mod unified_scan_api;
#[cfg(any(test, target_os = "android"))]
#[path = "vault_android/generated_packets.rs"]
#[rustfmt::skip]
mod generated_packets;
#[cfg(target_os = "android")]
mod vault_android;
mod vault_api;
mod viewing_api;
mod wallet_api;
pub use address_api::{
    VaultAddressClassificationResult, VaultAddressVerificationResult,
    vault_address_classify_candidate,
};
pub use export_api::{
    vault_custody_export_begin, vault_custody_export_cancel, vault_custody_export_finish,
};
pub use native_api::{
    VaultNativeDisplayResult, VaultNativeFinishResult, VaultNativeLeaseResult, VaultNativeStatus,
    VaultNativeToken, vault_native_cancel_handle,
};
pub use phrase_api::{
    VaultPhraseBeginResult, vault_custody_reveal_phrase, vault_phrase_reveal_begin,
};
pub use pq_transparent_api::vault_custody_pq_account_qr;
pub use round_abi::{
    VaultRoundAbortResult, VaultRoundCommitResult, VaultRoundDeliveryResult,
    VaultRoundDisplayResult, VaultRoundFrameResult, VaultRoundHiddenAcknowledgeResult,
    VaultRoundHiddenResult, VaultRoundLeaseResult, VaultRoundPreparedResult,
    VaultRoundResponseHandle, VaultRoundResponseResult, VaultRoundReviewResult,
    VaultRoundScanResult, VaultRoundScanStatusResult, vault_custody_round_finish,
    vault_custody_round_review, vault_custody_round_scan_begin, vault_round_abort_prepared,
    vault_round_acknowledge_hidden, vault_round_approve, vault_round_cancel_intake,
    vault_round_commit_prepared, vault_round_conceal_request, vault_round_mark_delivery_lost,
    vault_round_phase, vault_round_prepare_hidden, vault_round_prepared_review,
    vault_round_prepared_state, vault_round_redisplay, vault_round_response_frame,
    vault_round_rollback, vault_round_scan_frame, vault_round_scan_status,
    vault_round_terminal_cancel, vault_unified_scan_adopt_round,
};
pub use storage::{
    VAULT_SECURITY_EVENT_BEGIN, VAULT_SECURITY_EVENT_CANCEL, VAULT_SECURITY_EVENT_END,
    VAULT_SECURITY_EVENT_FLUSH_PENDING, VAULT_SECURITY_EVENT_RECORD, VAULT_SECURITY_FLAG_LOG_FLUSH,
    VAULT_SECURITY_SOURCE_BIOMETRICS_CONFIGURED, VAULT_SECURITY_SOURCE_IGNORED,
    VAULT_SECURITY_SOURCE_NETWORK, VAULT_SECURITY_SOURCE_PASSCODE_CHANGED,
    VAULT_SECURITY_SOURCE_PHRASE_PUBLISHED, VAULT_SECURITY_SOURCE_ROUND_RESPONSE,
    VAULT_SECURITY_SOURCE_SETUP_CREATED, VAULT_SECURITY_SOURCE_SETUP_RESTORED,
    VAULT_SECURITY_SOURCE_SIGNING_SETTINGS_CONFIGURED, VaultPolicyResult,
    vault_policy_setting_logged, vault_security_event, vault_security_log_flush,
    vault_security_log_read, vault_security_signal, vault_storage_install,
};
pub use unified_scan_api::vault_unified_scan_adopt_address;
pub use vault_api::{
    vault_custody_abort, vault_custody_complete_creation, vault_custody_complete_restore,
    vault_custody_create, vault_custody_dictionary, vault_custody_network_status,
    vault_custody_quiz_begin, vault_custody_quiz_choose, vault_custody_quiz_resume,
    vault_custody_quiz_return, vault_custody_render_account, vault_custody_restore,
    vault_custody_validate, vault_custody_words,
};
pub use viewing_api::admission::{
    VAULT_ADMISSION_BUSY, VAULT_ADMISSION_INACTIVE, VAULT_ADMISSION_OK, VAULT_ADMISSION_STORAGE,
    VAULT_ADMIT_CAMERA, VAULT_ADMIT_CLOSE, VAULT_ADMIT_OWNED, VAULT_ADMIT_READ, VAULT_ADMIT_RESUME,
    VAULT_ADMIT_START, VAULT_FACT_ADDRESS_ONLY, VAULT_FACT_CLEANUP_FAULT, VAULT_FACT_DELIBERATE,
    VAULT_FACT_DEVICE_SAFE, VAULT_FACT_FOREGROUND, VAULT_FACT_OPERATION, VAULT_FACT_PRESENTATION,
    VAULT_FACT_ROOT, VAULT_RETAIN_CLOSING, VAULT_RETAIN_ROOT_LOST, vault_activity_flags,
    vault_admission, vault_qr_display, vault_work_retained,
};
pub use viewing_api::private_work::{
    VAULT_WORK_ADDRESS_SCAN, VAULT_WORK_CREDENTIAL, VAULT_WORK_PHASE_PRIVATE,
    VAULT_WORK_PHASE_RETAINED, VAULT_WORK_PHASE_SIGNING_DISPLAY, VAULT_WORK_RETIRE_BACKGROUND,
    VAULT_WORK_RETIRE_INACTIVE, VAULT_WORK_RETIRE_LOCK, VAULT_WORK_SECRET_REVEAL, VAULT_WORK_SETUP,
    VAULT_WORK_SIGNING_ROUND, VAULT_WORK_UNIFIED_SCAN, vault_work_begin, vault_work_end,
    vault_work_fault, vault_work_faults, vault_work_pending, vault_work_phase,
    vault_work_retirement,
};
pub use viewing_api::unified_flow::*;
pub use viewing_api::wallet_selection;
pub use viewing_api::{
    VaultAdditionSnapshot, VaultCameraFrameResult, VaultCameraSnapshot, VaultCredentialPrompt,
    VaultCredentialSnapshot, VaultCredentialWork, VaultExtraWordSnapshot, VaultFlowSnapshot,
    VaultLifecycleResult, VaultPassphraseContextBeginResult, VaultPassphraseContextCloseResult,
    VaultPassphraseContextStateResult, VaultPermissionSnapshot, VaultPrivacyCoverResult,
    VaultProtectedSnapshot, VaultRevealReadResult, VaultRevealSnapshot, VaultSessionSnapshotResult,
    VaultSessionTransitionResult, VaultSetupSnapshot, VaultSetupWork, VaultSwitchSnapshot,
    VaultViewingInstallResult, VaultWalletContextCheckResult, vault_addition_ack,
    vault_addition_begin, vault_addition_cancel, vault_addition_effects_done,
    vault_addition_snapshot, vault_addition_step, vault_address_verify, vault_camera_frame,
    vault_camera_frame_delivered, vault_camera_reserve, vault_camera_snapshot,
    vault_credential_ack_action, vault_credential_authorized_read, vault_credential_begin,
    vault_credential_biometric_done, vault_credential_cancel, vault_credential_probe,
    vault_credential_prompt, vault_credential_prompt_done, vault_credential_snapshot,
    vault_credential_step, vault_credential_submit, vault_credential_take_grant,
    vault_credential_token, vault_credential_work, vault_credential_work_done,
    vault_custody_passphrase_context_prepare, vault_custody_viewing_install_prepare,
    vault_extra_word_ack, vault_extra_word_begin, vault_extra_word_cancel, vault_extra_word_close,
    vault_extra_word_commit, vault_extra_word_effects_done, vault_extra_word_fail,
    vault_extra_word_prepare, vault_extra_word_prepare_from_root, vault_extra_word_snapshot,
    vault_extra_word_submit, vault_extra_word_token, vault_flow_fragment, vault_flow_snapshot,
    vault_lifecycle_event, vault_passphrase_context_begin, vault_passphrase_context_cancel,
    vault_passphrase_context_close_begin, vault_passphrase_context_close_commit,
    vault_passphrase_context_commit, vault_passphrase_context_status,
    vault_passphrase_context_submit, vault_permission_snapshot, vault_privacy_transition,
    vault_protected_ack, vault_protected_begin, vault_protected_begin_work, vault_protected_cancel,
    vault_protected_is_slot_free, vault_protected_reveal_ack, vault_protected_reveal_begin,
    vault_protected_reveal_cancel, vault_protected_reveal_read, vault_protected_reveal_snapshot,
    vault_protected_reveal_step, vault_protected_reveal_store, vault_protected_snapshot,
    vault_protected_switch_ack, vault_protected_switch_begin, vault_protected_switch_cancel,
    vault_protected_switch_snapshot, vault_protected_switch_step, vault_protected_work_done,
    vault_session_snapshot, vault_session_transition, vault_setup_ack, vault_setup_action,
    vault_setup_begin, vault_setup_effects_done, vault_setup_erased, vault_setup_save,
    vault_setup_snapshot, vault_setup_submit, vault_setup_token, vault_setup_work,
    vault_setup_work_done, vault_setup_work_native, vault_viewing_install_begin,
    vault_viewing_install_cancel, vault_viewing_install_commit, vault_viewing_invalidate,
    vault_viewing_status, vault_wallet_context_check,
};
pub use wallet_api::biometric_settings::*;
pub use wallet_api::presentation::*;
pub use wallet_api::vault_wallet_call;

use std::{
    panic::{AssertUnwindSafe, catch_unwind},
    ptr,
    sync::{Mutex, OnceLock},
    time::{Duration, Instant},
};

use serde::{Deserialize, Serialize};
use vault_protocol::{Message, NetworkId, UrMessageType};
use zeroize::{Zeroize, Zeroizing};

const MAX_INPUT_BYTES: usize = 256 * 1024;
pub(crate) const MAX_OUTPUT_BYTES: usize = vault_protocol::signing_limits::REVIEW_JSON_BYTES;
const HANDLE_BYTES: usize = 32;
/// Sleep-inclusive action budgets are mirrored in the generated native limits.
/// Never extend internal drain or cancellation retries with the user window.
const SESSION_TIMEOUT: Duration = Duration::from_secs(300);
const CLEANUP_TIMEOUT: Duration = Duration::from_secs(120);
const CLEANUP_TIMEOUT_MS: u64 = CLEANUP_TIMEOUT.as_millis() as u64;

/// Each protected action owns a finite budget independently of presentation.
fn protected_action_deadline() -> Result<Instant, VaultNativeStatus> {
    Instant::now()
        .checked_add(SESSION_TIMEOUT)
        .ok_or(VaultNativeStatus::Internal)
}

fn release_expired(deadline: Instant) -> bool {
    #[cfg(test)]
    if let Some(now) = RELEASE_TIME.get() {
        return now >= deadline;
    }
    Instant::now() >= deadline
}

#[cfg(test)]
thread_local! {
    // Advance only the final publication check, without sleeping or changing other workers.
    static RELEASE_TIME: std::cell::Cell<Option<Instant>> = const { std::cell::Cell::new(None) };
}

use network_api::selected_network;
pub use network_api::{
    VaultNetworkAuthorizationResult, VaultNetworkStateResult, VaultNetworkSwitchResult,
    vault_network_authorization_begin, vault_network_bind_current, vault_network_state,
    vault_network_switch_begin, vault_network_switch_cancel, vault_network_switch_commit,
    vault_network_switch_prepare, vault_network_wallet_removed,
};
use viewing_api::network as network_api;

/// Returns the selected protocol `NetworkId` wire value (mainnet 1, testnet 2).
#[unsafe(no_mangle)]
pub extern "C" fn vault_signer_network() -> u32 {
    crate::ffi_guard(
        || {
            let _network_entry = crate::network_api::entry();
            selected_network() as u32
        },
        || 0,
    )
}

/// Returns public core support metadata without a custody or request owner.
/// Free the returned UTF-8 buffer with [`vault_mobile_free`].
#[unsafe(no_mangle)]
pub extern "C" fn vault_supported_network_upgrade_name() -> VaultMobileBuffer {
    crate::ffi_guard(
        || {
            into_buffer(
                vault_core::SupportedConsensusBranch::latest()
                    .display_name()
                    .as_bytes()
                    .to_vec(),
            )
        },
        || crate::into_buffer(Vec::new()),
    )
}

/// Classifies a bounded ASCII typed-UR header without reading its body.
/// All payments use round headers. Unknown protocol-namespace types return 8
/// for Vault update guidance (UnsupportedVersion, status 23). Retired signing
/// types return 9 for Wallet update guidance (RetiredRequest, status 35).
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

// Native message types that `UrMessageType` does not have.
pub(crate) const UR_UNSUPPORTED_PROTOCOL: u32 = 8;
pub(crate) const UR_RETIRED_PROTOCOL: u32 = 9;

pub(crate) fn native_ur_message_type(bytes: &[u8]) -> u32 {
    let binary_kind = vault_protocol::binary_qr_message_type(bytes);
    if binary_kind != UrMessageType::Unknown {
        return binary_kind as u32;
    }
    if is_retired_signing_header(bytes) {
        return UR_RETIRED_PROTOCOL;
    }
    match vault_protocol::ur_message_type_bytes(bytes) {
        UrMessageType::Unknown if vault_protocol::is_protocol_ur_type_bytes(bytes) => {
            UR_UNSUPPORTED_PROTOCOL
        }
        kind => kind as u32,
    }
}

/// Only a Vizor Wallet older than this Vault still shows these flat types. A QR
/// may carry its header in either ASCII case. No body is parsed or admitted.
fn is_retired_signing_header(bytes: &[u8]) -> bool {
    [
        b"ur:vv-sign-request/".as_slice(),
        b"ur:vv-sign-response/",
        b"ur:vv-batch-request/",
        b"ur:vv-batch-response/",
    ]
    .into_iter()
    .any(|retired| {
        bytes
            .get(..retired.len())
            .is_some_and(|header| header.eq_ignore_ascii_case(retired))
    })
}

pub(crate) fn unsupported_request_status(fragment: &str) -> VaultNativeStatus {
    match native_ur_message_type(fragment.as_bytes()) {
        UR_UNSUPPORTED_PROTOCOL => VaultNativeStatus::UnsupportedVersion,
        UR_RETIRED_PROTOCOL => VaultNativeStatus::RetiredRequest,
        _ => VaultNativeStatus::UnsupportedRequest,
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
    one_time_policy::POLICY.reset_for_test();
    storage::reset_for_test();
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
    wallet_api::reset_cleanup_test_hooks();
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
            vault_custody_viewing_install_prepare(
                begun.install.clone(),
                payload.as_ptr(),
                payload.len(),
            )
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
pub(crate) fn round_camera_stopped_test(
    token: VaultNativeToken,
) -> crate::round_abi::VaultRoundHiddenResult {
    match crate::round_api::camera_stopped(&crate::round_api::RoundScanHandle::from_token(token)) {
        Ok(value) => crate::round_abi::VaultRoundHiddenResult {
            status: crate::VaultNativeStatus::Ok,
            hidden: value.hidden.into_token(),
        },
        Err(status) => crate::round_abi::VaultRoundHiddenResult::error(status),
    }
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

#[derive(Default)]
enum SessionState {
    #[default]
    Idle,
    Phrase(phrase_api::PhraseSession),
    Address(address_api::AddressSession),
    UnifiedScan(unified_scan_api::UnifiedScanSession),
    ExportAuthorizing(export_api::ExportAuthorizingSession),
    Exporting(export_api::ExportingSession),
    Round(Box<round_api::RoundSession>),
}

#[derive(Default)]
struct SessionOwner {
    state: SessionState,
}

#[derive(Clone, Copy, Debug)]
enum StableError {
    InputTooLarge,
    InvalidInput,
    #[cfg(test)]
    InvalidHex,
    InvalidAccount,
    TransportLimit,
    WrongNetwork,
    UnsupportedRequest,
    InvalidHandle,
    SessionExpired,
    InternalError,
}

impl SessionOwner {
    fn is_idle(&self) -> bool {
        matches!(self.state, SessionState::Idle)
    }

    fn cancel_handle(
        &mut self,
        handle: &[u8; HANDLE_BYTES],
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

    fn is_expired(&self, now: Instant) -> bool {
        match &self.state {
            SessionState::Idle => false,
            SessionState::Phrase(phrase) => {
                phrase.stage != phrase_api::PhraseStage::Revealed
                    && now.saturating_duration_since(phrase.opened_at) >= SESSION_TIMEOUT
            }
            SessionState::Address(_) | SessionState::UnifiedScan(_) => false,
            SessionState::Round(_) => false,
            _ => false,
        }
    }

    fn clear_expired(&mut self, now: Instant) {
        if self.is_expired(now) {
            self.state = SessionState::Idle;
        }
    }

    fn active_handle(&self) -> Option<&[u8; HANDLE_BYTES]> {
        match &self.state {
            SessionState::Idle => None,
            SessionState::Phrase(phrase) => Some(&phrase.handle),
            SessionState::Address(address) => Some(&address.handle),
            SessionState::UnifiedScan(unified) => Some(&unified.token),
            SessionState::Round(_) => None,
            state if export_api::is_export_state(state) => export_api::active_handle(state),
            _ => None,
        }
    }
}
#[cfg(test)]
fn decode_hex(value: &str) -> Result<Vec<u8>, StableError> {
    if value.len() > MAX_INPUT_BYTES * 2 || !value.len().is_multiple_of(2) {
        return Err(StableError::InvalidHex);
    }
    hex::decode(value).map_err(|_| StableError::InvalidHex)
}

fn random_handle() -> Result<VaultNativeToken, StableError> {
    let mut handle = VaultNativeToken::default();
    fill_random_handle(&mut handle.bytes)?;
    Ok(handle)
}

/// Fills a handle in place, so that a secret one is only ever in its owner.
fn fill_random_handle(handle: &mut [u8; HANDLE_BYTES]) -> Result<(), StableError> {
    getrandom::fill(handle).map_err(|_| StableError::InternalError)?;
    if *handle == [0; HANDLE_BYTES] {
        getrandom::fill(handle).map_err(|_| StableError::InternalError)?;
    }
    if *handle == [0; HANDLE_BYTES] {
        return Err(StableError::InternalError);
    }
    Ok(())
}

fn serialize_json(value: &impl Serialize) -> Result<Vec<u8>, StableError> {
    let bytes = serde_json::to_vec(value).map_err(|_| StableError::InternalError)?;
    if bytes.len() > MAX_OUTPUT_BYTES {
        return Err(StableError::InternalError);
    }
    Ok(bytes)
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

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "lowercase", deny_unknown_fields)]
enum ResetCommand {
    Reset {},
}

// This shared cleanup entry is not flat request intake. In particular, it
// cannot replace the exact round owner or invalidate the selected identity.
fn reset_bytes(input: &[u8]) -> Vec<u8> {
    let error = |code: &str| {
        serde_json::to_vec(&serde_json::json!({
            "ok": false, "error": code,
        }))
        .expect("fixed reset error is serializable")
    };
    if input.len() > MAX_INPUT_BYTES {
        return error("input_too_large");
    }
    let Ok(text) = std::str::from_utf8(input) else {
        return error("invalid_utf8");
    };
    if serde_json::from_str::<ResetCommand>(text).is_err() {
        return error("invalid_json");
    }
    if viewing_api::cleanup_if_poisoned() {
        return error("internal_error");
    }
    native_api::with_owner(|owner| {
        if matches!(owner.state, SessionState::Round(_)) {
            return error("session_pending");
        }
        owner.state = SessionState::Idle;
        vault_api::reset_draft();
        br#"{"ok":true}"#.to_vec()
    })
    .unwrap_or_else(|_| error("internal_error"))
}

/// Dispatches only the retained shared reset command; request intake is native-only.
///
/// # Safety
/// `input` must remain readable and unchanged for `len` bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_mobile_call(input: *const u8, len: usize) -> VaultMobileBuffer {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| {
        if len > MAX_INPUT_BYTES {
            return br#"{"ok":false,"error":"input_too_large"}"#.to_vec();
        }
        if input.is_null() {
            return br#"{"ok":false,"error":"invalid_input"}"#.to_vec();
        }
        // SAFETY: The caller keeps this bounded region readable and unchanged.
        reset_bytes(unsafe { std::slice::from_raw_parts(input, len) })
    }));
    into_buffer(result.unwrap_or_else(|_| br#"{"ok":false,"error":"internal_error"}"#.to_vec()))
}

/// # Safety
///
/// `buffer` must contain the exact pointer and length returned by this library,
/// and it must be returned exactly once with no concurrent access.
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
    pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_signerNetwork<'local>(
        _env: JNIEnv<'local>,
        _object: JObject<'local>,
    ) -> jint {
        crate::ffi_guard(|| vault_signer_network() as jint, || 0)
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_supportedNetworkUpgradeName<
        'local,
    >(
        env: JNIEnv<'local>,
        _object: JObject<'local>,
    ) -> jstring {
        crate::ffi_guard(
            || {
                env.new_string(vault_core::SupportedConsensusBranch::latest().display_name())
                    .map(|value| value.into_raw())
                    .unwrap_or(std::ptr::null_mut())
            },
            std::ptr::null_mut,
        )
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
    pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_call<'local>(
        env: JNIEnv<'local>,
        _object: JObject<'local>,
        payload: JByteArray<'local>,
    ) -> jbyteArray {
        let result = catch_unwind(AssertUnwindSafe(|| {
            let length = env
                .get_array_length(&payload)
                .map_err(|_| StableError::InvalidInput)? as usize;
            let response = Zeroizing::new(if length > MAX_INPUT_BYTES {
                br#"{"ok":false,"error":"input_too_large"}"#.to_vec()
            } else {
                let bytes = Zeroizing::new(
                    env.convert_byte_array(&payload)
                        .map_err(|_| StableError::InvalidInput)?,
                );
                reset_bytes(&bytes)
            });
            env.byte_array_from_slice(&response)
                .map(|array| array.into_raw())
                .map_err(|_| StableError::InternalError)
        }));
        match result {
            Ok(Ok(array)) => array,
            Ok(Err(_)) | Err(_) => {
                let response = Zeroizing::new(br#"{"ok":false,"error":"internal_error"}"#.to_vec());
                env.byte_array_from_slice(&response)
                    .map(|array| array.into_raw())
                    .unwrap_or(ptr::null_mut())
            }
        }
    }
}

#[cfg(test)]
pub(crate) fn public_orchard_address(
    network: vault_protocol::NetworkId,
    seed: &[u8],
    index: [u8; 11],
) -> Result<String, vault_core::Error> {
    Ok(
        vault_store::synthetic_account::account_context(network, seed)?
            .orchard_receive_address(index),
    )
}

#[cfg(test)]
mod test_governance;

#[cfg(test)]
mod tests;
