//! Shared mobile request owner and separate JSON/direct-native boundaries.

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
    VaultNativeDisplayResult, VaultNativeFinishResult, VaultNativeLeaseResult, VaultNativeStatus,
    VaultNativeToken, vault_native_cancel_handle,
};
pub use one_time_policy::vault_one_time_address_verification_policy_set;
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
    vault_round_acknowledge_hidden, vault_round_approve, vault_round_camera_stopped,
    vault_round_cancel_intake, vault_round_commit_prepared, vault_round_conceal_request,
    vault_round_mark_delivery_lost, vault_round_prepare_hidden, vault_round_prepared_review,
    vault_round_prepared_state, vault_round_redisplay, vault_round_response_frame,
    vault_round_rollback, vault_round_scan_frame, vault_round_scan_status,
    vault_round_terminal_cancel, vault_unified_scan_adopt_round,
};
pub use unified_scan_api::{vault_unified_scan_adopt_address, vault_unified_scan_begin};
pub use vault_api::{
    vault_custody_abort, vault_custody_complete_creation, vault_custody_complete_restore,
    vault_custody_create, vault_custody_dictionary, vault_custody_network_status,
    vault_custody_quiz_begin, vault_custody_quiz_choose, vault_custody_quiz_resume,
    vault_custody_quiz_return, vault_custody_render_account, vault_custody_restore,
    vault_custody_validate, vault_custody_words,
};
pub use viewing_api::private_work::{
    VAULT_WORK_ADDRESS_SCAN, VAULT_WORK_CREDENTIAL, VAULT_WORK_PHASE_PRIVATE,
    VAULT_WORK_PHASE_RETAINED, VAULT_WORK_RETIRE_BACKGROUND, VAULT_WORK_RETIRE_INACTIVE,
    VAULT_WORK_RETIRE_LOCK, VAULT_WORK_SECRET_REVEAL, VAULT_WORK_SETUP, VAULT_WORK_SIGNING_ROUND,
    VAULT_WORK_UNIFIED_SCAN, vault_work_begin, vault_work_end, vault_work_fault, vault_work_faults,
    vault_work_pending, vault_work_phase, vault_work_retirement,
};
pub use viewing_api::wallet_selection;
pub use viewing_api::{
    VaultAutoLockResult, VaultPassphraseContextBeginResult, VaultPassphraseContextCloseResult,
    VaultPassphraseContextStateResult, VaultPrivacyCoverResult, VaultSessionSnapshotResult,
    VaultSessionTransitionResult, VaultViewingInstallResult, VaultWalletContextCheckResult,
    vault_auto_lock_event, vault_custody_passphrase_context_prepare,
    vault_custody_viewing_install_prepare, vault_passphrase_context_begin,
    vault_passphrase_context_cancel, vault_passphrase_context_close_begin,
    vault_passphrase_context_close_commit, vault_passphrase_context_commit,
    vault_passphrase_context_status, vault_passphrase_context_submit, vault_privacy_transition,
    vault_session_snapshot, vault_session_transition, vault_viewing_install_begin,
    vault_viewing_install_cancel, vault_viewing_install_commit, vault_viewing_invalidate,
    vault_viewing_status, vault_wallet_context_check,
};
pub use wallet_api::vault_wallet_call;

use std::{
    panic::{AssertUnwindSafe, catch_unwind},
    ptr,
    sync::{Mutex, OnceLock},
    time::{Duration, Instant},
};

use serde::{Deserialize, Serialize};
use vault_core::AccountContext;
use vault_protocol::{Message, NetworkId, UrMessageType};
use zeroize::{Zeroize, Zeroizing};

const MAX_INPUT_BYTES: usize = 256 * 1024;
pub(crate) const MAX_OUTPUT_BYTES: usize = vault_protocol::signing_limits::REVIEW_JSON_BYTES;
const HANDLE_BYTES: usize = 32;
const SESSION_TIMEOUT: Duration = Duration::from_secs(120);

/// Each protected action owns a finite budget independently of presentation.
fn protected_action_deadline() -> Result<Instant, VaultNativeStatus> {
    #[cfg(test)]
    let duration = Duration::from_millis(
        PROTECTED_ACTION_TIMEOUT_MS.load(std::sync::atomic::Ordering::SeqCst),
    );
    #[cfg(not(test))]
    let duration = SESSION_TIMEOUT;
    Instant::now()
        .checked_add(duration)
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

#[cfg(test)]
static PROTECTED_ACTION_TIMEOUT_MS: std::sync::atomic::AtomicU64 =
    std::sync::atomic::AtomicU64::new(120_000);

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
/// A post-quantum message has the type of the round message in the same role:
/// one native route carries both. Unknown protocol-namespace types return 8 for
/// local update guidance.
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
    // Retired families are recognized only to preserve the native refusal code.
    // No body from these headers is parsed or admitted.
    let header = &bytes[..bytes.len().min(vault_protocol::MAX_UR_TYPE_HEADER_BYTES)];
    for (prefix, kind) in [
        (b"ur:vv-sign-request/".as_slice(), 2),
        (b"ur:vv-sign-response/".as_slice(), 3),
        (b"ur:vv-batch-request/".as_slice(), 6),
        (b"ur:vv-batch-response/".as_slice(), 7),
    ] {
        if header.starts_with(prefix) {
            return kind;
        }
    }
    let kind = vault_protocol::ur_message_type_bytes(bytes);
    match kind {
        UrMessageType::Unknown if vault_protocol::is_protocol_ur_type_bytes(bytes) => 8,
        UrMessageType::PqRequest => UrMessageType::RoundRequest as u32,
        UrMessageType::PqResponse => UrMessageType::RoundResponse as u32,
        kind => kind as u32,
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
    PROTECTED_ACTION_TIMEOUT_MS.store(120_000, std::sync::atomic::Ordering::SeqCst);
    one_time_policy::POLICY.reset_for_test();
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
        vault_signer_network() as jint
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_supportedNetworkUpgradeName<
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
mod tests {
    use super::*;

    fn account_for(network: NetworkId) -> vault_protocol::AccountExport {
        use vault_store::native_vault::{VaultDraft, WORD_COUNT};
        let mut words = [0; WORD_COUNT];
        words[23] = 102;
        let draft = VaultDraft::restore_for_network(&words, network).unwrap();

        draft.complete_restore().unwrap().account_export().unwrap()
    }

    pub(crate) fn selected_vault_wires() -> &'static (Vec<u8>, Vec<u8>) {
        static WIRES: OnceLock<(Vec<u8>, Vec<u8>)> = OnceLock::new();
        WIRES.get_or_init(|| match selected_network() {
            NetworkId::Testnet => (
                include_bytes!("../../../fixtures/native-vault/account-export.cbor").to_vec(),
                include_bytes!("../../../fixtures/native-vault/request.cbor").to_vec(),
            ),
            NetworkId::Mainnet => {
                let account = account_for(NetworkId::Mainnet);
                let fixture =
                    vault_test_host::fixture::build_vault_fixture_for_network(NetworkId::Mainnet)
                        .unwrap();
                assert_eq!(account.canonical_ufvk, fixture.account_ufvk);
                let request = vault_protocol::SigningRequest::new(
                    vault_protocol::RequestId::new([0x6d; 32]),
                    NetworkId::Mainnet,
                    account.account_commitment,
                    fixture.signer_pczt,
                )
                .unwrap();
                (
                    Message::AccountExport(account).encode().unwrap(),
                    vault_test_host::round_fixture::single_request(request)
                        .unwrap()
                        .encode()
                        .unwrap(),
                )
            }
        })
    }

    #[test]
    fn shared_reset_rejects_retired_commands_and_preserves_a_live_round() {
        let _serial = global_c_abi_test_guard();
        let parsed = |input: &[u8]| {
            serde_json::from_slice::<serde_json::Value>(&reset_bytes(input)).unwrap()
        };
        for command in [
            "open",
            "scanbegin",
            "scanframe",
            "review",
            "cancel",
            "displayaccount",
        ] {
            let input = format!(r#"{{"op":"{command}"}}"#);
            assert_eq!(parsed(input.as_bytes())["error"], "invalid_json");
        }
        assert_eq!(
            parsed(br#"{"op":"reset","extra":true}"#)["error"],
            "invalid_json"
        );
        assert_eq!(parsed(br#"{"op":"reset"}"#)["ok"], true);
        let mut words = [0; 24];
        words[23] = 102;
        let material =
            vault_store::native_vault::VaultDraft::restore_for_network(&words, selected_network())
                .unwrap()
                .complete_restore()
                .unwrap();
        install_viewing_for_test(material.protected_payload().unwrap().as_slice());
        let scan = vault_custody_round_scan_begin();
        assert_eq!(scan.status, VaultNativeStatus::Ok);
        assert_eq!(parsed(br#"{"op":"reset"}"#)["error"], "session_pending");
        assert_eq!(
            vault_round_scan_status(scan.scan.clone()).status,
            VaultNativeStatus::Ok
        );
        assert_eq!(vault_round_cancel_intake(scan.scan), VaultNativeStatus::Ok);
        assert_eq!(vault_viewing_status(), VaultNativeStatus::Ok);
    }

    #[test]
    fn retired_flat_entry_points_are_absent_from_the_public_header() {
        let header = include_str!("../include/vault_mobile.h");
        for symbol in [
            "vault_request_profile(",
            "vault_native_begin(",
            "vault_native_begin_independent_batch(",
            "vault_native_status(",
            "vault_native_rollback(",
            "vault_native_abort(",
            "vault_native_finish(",
            "vault_native_render_response(",
            "vault_spend_",
            "vault_custody_spend_",
            "vault_custody_independent_batch_review(",
            "vault_custody_begin_review_scan(",
            "vault_custody_begin_multiple_recipient_review_scan(",
            "vault_custody_begin_independent_batch_review_scan(",
        ] {
            assert!(!header.contains(symbol), "retired symbol remains: {symbol}");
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

    use serde_json::{Value, json};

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

    #[test]
    fn runtime_network_defaults_to_mainnet() {
        let _guard = global_c_abi_test_guard();
        assert_eq!(vault_signer_network(), NetworkId::Mainnet as u32);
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
    fn retired_headers_preserve_native_refusal_without_decoding_the_body() {
        for (name, expected) in [
            ("sign-request", 2),
            ("sign-response", 3),
            ("batch-request", 6),
            ("batch-response", 7),
        ] {
            let frame = format!("ur:vv-{name}/not-a-body");
            assert_eq!(native_ur_message_type(frame.as_bytes()), expected);
            assert_eq!(
                unsupported_request_status(&frame),
                VaultNativeStatus::UnsupportedRequest
            );
        }
        assert_eq!(native_ur_message_type(b"ur:vv-future/body"), 8);
        assert_eq!(
            unsupported_request_status("ur:vv-future/body"),
            VaultNativeStatus::UnsupportedVersion
        );
        for (frame, expected) in [("ur:vv-pq-request/body", 4), ("ur:vv-pq-response/body", 5)] {
            assert_eq!(native_ur_message_type(frame.as_bytes()), expected);
            assert_eq!(
                unsupported_request_status(frame),
                VaultNativeStatus::UnsupportedRequest
            );
        }
        for frame in [
            "ur:vv-sign-request",
            "ur:vv-SIGN-request/body",
            "ur:vv-sign-request!/body",
            "ur:other-sign-request/body",
        ] {
            assert_eq!(native_ur_message_type(frame.as_bytes()), 0);
            assert_eq!(
                unsupported_request_status(frame),
                VaultNativeStatus::UnsupportedRequest
            );
        }
    }

    #[test]
    fn oversized_known_frame_retains_its_typed_classification() {
        let _global = crate::global_c_abi_test_guard();
        let header = format!("ur:{}/", "vv-sign-request");
        let frame = [
            header.as_bytes(),
            &[0xff; vault_protocol::MAX_UR_FRAGMENT_BYTES],
        ]
        .concat();
        // SAFETY: The owned input remains readable throughout this call.
        assert_eq!(
            unsafe { super::vault_ur_message_type(frame.as_ptr(), frame.len()) },
            2
        );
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
}
