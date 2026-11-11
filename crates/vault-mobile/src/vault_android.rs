//! Direct JNI recovery access; no Flutter channel exposes these methods.

use super::*;
use crate::android::{fixed_bytes, native_packet, native_token};
use jni::{
    JNIEnv,
    objects::{JByteArray, JByteBuffer, JObject},
    sys::{jbyteArray, jint, jlong},
};
use std::{
    ffi::CString,
    fs::File,
    os::fd::{AsRawFd, FromRawFd},
    os::unix::fs::MetadataExt,
};
use vault_core::native_vault::PAYLOAD_BYTES;

static REMOVAL_FILES: crate::vault_files::VaultFileOwners =
    crate::vault_files::VaultFileOwners::new();

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_walletCall<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    command: jint,
    input: JByteBuffer<'local>,
    length: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        if command < 0 || !(32..=4096).contains(&length) {
            return ptr::null_mut();
        }
        let Ok(capacity) = env.get_direct_buffer_capacity(&input) else {
            return ptr::null_mut();
        };
        if capacity != length as usize {
            return ptr::null_mut();
        }
        let Ok(address) = env.get_direct_buffer_address(&input) else {
            return ptr::null_mut();
        };
        if address.is_null() {
            return ptr::null_mut();
        }
        // SAFETY: The direct native owner keeps this exact bounded buffer live and immutable.
        let result = unsafe { vault_wallet_call(command as u32, address.cast_const(), capacity) };
        buffer_packet(&env, result)
    }))
    .unwrap_or(ptr::null_mut())
}

fn qr_lifetime_policy_packet(env: &JNIEnv<'_>, result: VaultQrLifetimePolicyResult) -> jbyteArray {
    let mut payload = [0_u8; 12];
    payload[..4].copy_from_slice(&result.lifetime_kind.to_be_bytes());
    payload[4..].copy_from_slice(&result.revision.to_be_bytes());
    native_packet(env, result.status, &payload).unwrap_or(ptr::null_mut())
}

fn qr_lifetime_lease_packet(
    env: &JNIEnv<'_>,
    result: VaultQrLifetimeLeaseResult,
    cancel: impl FnOnce(VaultNativeToken) -> VaultNativeStatus,
) -> jbyteArray {
    let mut payload = [0_u8; 40];
    payload[..32].copy_from_slice(&result.lease.bytes);
    payload[32..36].copy_from_slice(&result.lifetime_kind.to_be_bytes());
    payload[36..].copy_from_slice(&result.remaining_ms.to_be_bytes());
    let delivered = catch_unwind(AssertUnwindSafe(|| {
        native_packet(env, result.status, &payload)
    }))
    .unwrap_or(Err(VaultNativeStatus::Internal));
    if delivered.is_err() && result.status == VaultNativeStatus::Ok {
        let cleaned = catch_unwind(AssertUnwindSafe(|| cancel(result.lease)))
            .unwrap_or(VaultNativeStatus::Internal);
        if !matches!(
            cleaned,
            VaultNativeStatus::Ok
                | VaultNativeStatus::Expired
                | VaultNativeStatus::InvalidHandle
                | VaultNativeStatus::InvalidLease
        ) {
            return ptr::null_mut();
        }
    }
    delivered.unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_oneTimeAddressVerificationPolicySet(
    _env: JNIEnv<'_>,
    _object: JObject<'_>,
    enabled: jint,
) -> jint {
    if enabled < 0 {
        VaultNativeStatus::InvalidInput as jint
    } else {
        vault_one_time_address_verification_policy_set(enabled as u32) as jint
    }
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_qrLifetimePolicy<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        qr_lifetime_policy_packet(&env, vault_qr_lifetime_policy())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_qrLifetimePolicySet<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    lifetime_kind: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = if lifetime_kind < 0 {
            VaultQrLifetimePolicyResult {
                status: VaultNativeStatus::InvalidInput,
                lifetime_kind: 0,
                revision: 0,
            }
        } else {
            vault_qr_lifetime_policy_set(lifetime_kind as u32)
        };
        qr_lifetime_policy_packet(&env, result)
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_beginVaultRemovalFiles<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    directory: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let opened = (|| {
            let length = env
                .get_array_length(&directory)
                .map_err(|_| VaultNativeStatus::InvalidInput)?;
            if !(1..=4096).contains(&length) {
                return Err(VaultNativeStatus::InvalidInput);
            }
            let bytes = env
                .convert_byte_array(&directory)
                .map_err(|_| VaultNativeStatus::InvalidInput)?;
            let path = CString::new(bytes).map_err(|_| VaultNativeStatus::InvalidInput)?;
            REMOVAL_FILES.begin(path)
        })();
        let (status, token) = match opened {
            Ok(token) => (VaultNativeStatus::Ok, token),
            Err(status) => (status, [0; 32]),
        };
        match native_packet(&env, status, &token) {
            Ok(packet) => packet,
            Err(_) => {
                if status == VaultNativeStatus::Ok {
                    let _ = REMOVAL_FILES.close(&token);
                }
                ptr::null_mut()
            }
        }
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_stepVaultRemovalFiles<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
    stage: jint,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        let token = match native_token(&env, &token) {
            Ok(token) => token,
            Err(status) => return status as jint,
        };
        if stage < 0 {
            return VaultNativeStatus::InvalidInput as jint;
        }
        REMOVAL_FILES.step(&token.bytes, stage as u32) as jint
    }))
    .unwrap_or(VaultNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_closeVaultRemovalFiles<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| match native_token(&env, &token) {
        Ok(token) => REMOVAL_FILES.close(&token.bytes) as jint,
        Err(status) => status as jint,
    }))
    .unwrap_or(VaultNativeStatus::Internal as jint)
}

struct NativeBuffer(VaultNativeFinishResult);
impl Drop for NativeBuffer {
    fn drop(&mut self) {
        // SAFETY: The native entry point allocated this buffer exactly once.
        let buffer = std::mem::replace(&mut self.0.response, VaultMobileBuffer::empty());
        unsafe { vault_mobile_free(buffer) };
    }
}

struct NativeReviewBuffer(VaultSpendReviewResult);
impl Drop for NativeReviewBuffer {
    fn drop(&mut self) {
        let buffer = std::mem::replace(&mut self.0.review_json, VaultMobileBuffer::empty());
        // SAFETY: The schema-2 review entry point allocated this buffer once.
        unsafe { vault_mobile_free(buffer) };
    }
}

struct NativeIndependentBatchReviewBuffer(VaultIndependentBatchReviewResult);
impl Drop for NativeIndependentBatchReviewBuffer {
    fn drop(&mut self) {
        let buffer = std::mem::replace(&mut self.0.review_json, VaultMobileBuffer::empty());
        // SAFETY: The native review entry point allocated this buffer once.
        unsafe { vault_mobile_free(buffer) };
    }
}

struct NativeDisplayBuffer(VaultNativeDisplayResult);
impl Drop for NativeDisplayBuffer {
    fn drop(&mut self) {
        let buffer = std::mem::replace(&mut self.0.display, VaultMobileBuffer::empty());
        // SAFETY: The schema-2 display entry point allocated this buffer once.
        unsafe { vault_mobile_free(buffer) };
    }
}

struct NativeRoundReviewBuffer(VaultRoundReviewResult);
impl Drop for NativeRoundReviewBuffer {
    fn drop(&mut self) {
        let buffer = std::mem::replace(&mut self.0.review_json, VaultMobileBuffer::empty());
        // SAFETY: The round review entry point allocated this buffer once.
        unsafe { vault_mobile_free(buffer) };
    }
}

struct NativeRoundDisplayBuffer(VaultRoundDisplayResult);
impl Drop for NativeRoundDisplayBuffer {
    fn drop(&mut self) {
        let buffer = std::mem::replace(&mut self.0.metadata_json, VaultMobileBuffer::empty());
        // SAFETY: The round redisplay entry point allocated this buffer once.
        unsafe { vault_mobile_free(buffer) };
    }
}

struct NativeRoundFrameBuffer(VaultRoundFrameResult);
impl Drop for NativeRoundFrameBuffer {
    fn drop(&mut self) {
        let buffer = std::mem::replace(&mut self.0.modules, VaultMobileBuffer::empty());
        // SAFETY: The indexed round-frame entry point allocated this buffer once.
        unsafe { vault_mobile_free(buffer) };
    }
}

fn direct_payload<'local>(
    env: &JNIEnv<'local>,
    buffer: &JByteBuffer<'local>,
) -> Result<&'local [u8], VaultNativeStatus> {
    let capacity = env
        .get_direct_buffer_capacity(buffer)
        .map_err(|_| VaultNativeStatus::InvalidInput)?;
    if capacity != PAYLOAD_BYTES {
        return Err(VaultNativeStatus::InvalidInput);
    }
    let address = env
        .get_direct_buffer_address(buffer)
        .map_err(|_| VaultNativeStatus::InvalidInput)?;
    if address.is_null() {
        return Err(VaultNativeStatus::InvalidInput);
    }
    // SAFETY: JNI keeps this direct buffer live, and the native input owner
    // keeps its bytes unchanged without concurrent mutation through this call.
    Ok(unsafe { std::slice::from_raw_parts(address.cast_const(), capacity) })
}

fn append_round_response(output: &mut Vec<u8>, response: VaultRoundResponseHandle) {
    output.extend_from_slice(&response.display.bytes);
    output.extend_from_slice(&response.acknowledgement.bytes);
}

fn round_scan_packet(env: &JNIEnv<'_>, result: VaultRoundScanResult) -> jbyteArray {
    let mut output = [0u8; 52];
    output[..32].copy_from_slice(&result.scan.bytes);
    output[32..36].copy_from_slice(&result.unique_fragments.to_be_bytes());
    output[36..40].copy_from_slice(&result.expected_fragments.to_be_bytes());
    output[40..44].copy_from_slice(&result.lifetime_kind.to_be_bytes());
    output[44..48].copy_from_slice(&result.remaining_ms.to_be_bytes());
    output[48..52].copy_from_slice(&result.frame_state.to_be_bytes());
    native_packet(env, result.status, &output).unwrap_or_else(|_| {
        if result.status == VaultNativeStatus::Ok || result.status == VaultNativeStatus::Pending {
            let _ = vault_round_cancel_intake(result.scan);
        }
        ptr::null_mut()
    })
}

fn round_status_packet(env: &JNIEnv<'_>, result: VaultRoundScanStatusResult) -> jbyteArray {
    let mut output = [0u8; 20];
    output[..4].copy_from_slice(&result.phase.to_be_bytes());
    output[4..8].copy_from_slice(&result.unique_fragments.to_be_bytes());
    output[8..12].copy_from_slice(&result.expected_fragments.to_be_bytes());
    output[12..16].copy_from_slice(&result.lifetime_kind.to_be_bytes());
    output[16..20].copy_from_slice(&result.remaining_ms.to_be_bytes());
    native_packet(env, result.status, &output).unwrap_or(ptr::null_mut())
}

fn round_hidden_packet(env: &JNIEnv<'_>, result: VaultRoundHiddenResult) -> jbyteArray {
    let mut output = [0u8; 40];
    output[..32].copy_from_slice(&result.hidden.bytes);
    output[32..36].copy_from_slice(&result.lifetime_kind.to_be_bytes());
    output[36..].copy_from_slice(&result.remaining_ms.to_be_bytes());
    native_packet(env, result.status, &output).unwrap_or(ptr::null_mut())
}

fn round_hidden_outcome_packet(
    env: &JNIEnv<'_>,
    result: VaultRoundHiddenAcknowledgeResult,
) -> jbyteArray {
    round_hidden_outcome_packet_with(
        result,
        |status, output| native_packet(env, status, output),
        |terminal| vault_round_terminal_cancel(terminal),
    )
}

fn round_hidden_outcome_packet_with(
    result: VaultRoundHiddenAcknowledgeResult,
    deliver: impl FnOnce(VaultNativeStatus, &[u8]) -> Result<jbyteArray, VaultNativeStatus>,
    cancel: impl FnOnce(VaultNativeToken) -> VaultNativeStatus,
) -> jbyteArray {
    let mut output = Zeroizing::new(Vec::with_capacity(172));
    output.extend_from_slice(&result.outcome.to_be_bytes());
    output.extend_from_slice(&result.review.bytes);
    output.extend_from_slice(&result.request_retire.bytes);
    output.extend_from_slice(&result.terminal_cancel.bytes);
    append_round_response(&mut output, result.response);
    output.extend_from_slice(&result.lifetime_kind.to_be_bytes());
    output.extend_from_slice(&result.remaining_ms.to_be_bytes());
    deliver(result.status, &output).unwrap_or_else(|_| {
        if result.status == VaultNativeStatus::Ok && matches!(result.outcome, 1 | 3) {
            let _ = cancel(result.terminal_cancel);
        }
        ptr::null_mut()
    })
}

fn round_lease_packet(env: &JNIEnv<'_>, result: VaultRoundLeaseResult) -> jbyteArray {
    let mut output = Zeroizing::new(Vec::with_capacity(40));
    output.extend_from_slice(&result.lease.bytes);
    output.extend_from_slice(&result.lifetime_kind.to_be_bytes());
    output.extend_from_slice(&result.remaining_ms.to_be_bytes());
    native_packet(env, result.status, &output).unwrap_or(ptr::null_mut())
}

fn round_response_packet(env: &JNIEnv<'_>, result: VaultRoundResponseResult) -> jbyteArray {
    let mut output = Zeroizing::new(Vec::with_capacity(72));
    append_round_response(&mut output, result.response);
    output.extend_from_slice(&result.lifetime_kind.to_be_bytes());
    output.extend_from_slice(&result.remaining_ms.to_be_bytes());
    native_packet(env, result.status, &output).unwrap_or(ptr::null_mut())
}

fn direct_passphrase<'local>(
    env: &JNIEnv<'local>,
    buffer: &JByteBuffer<'local>,
    length: jint,
) -> Result<&'local [u8], VaultNativeStatus> {
    let length = usize::try_from(length).map_err(|_| VaultNativeStatus::InvalidInput)?;
    if length > vault_core::passphrase::MAX_RAW_PASSPHRASE_BYTES {
        return Err(VaultNativeStatus::ResourceLimit);
    }
    let capacity = env
        .get_direct_buffer_capacity(buffer)
        .map_err(|_| VaultNativeStatus::InvalidInput)?;
    if length > capacity {
        return Err(VaultNativeStatus::InvalidInput);
    }
    if length == 0 {
        return Ok(&[]);
    }
    let address = env
        .get_direct_buffer_address(buffer)
        .map_err(|_| VaultNativeStatus::InvalidInput)?;
    if address.is_null() {
        return Err(VaultNativeStatus::InvalidInput);
    }
    // SAFETY: The native input overlay owns the live direct allocation and keeps
    // it unchanged without concurrent mutation for this synchronous call. Only
    // its explicitly bounded prefix is borrowed. Kotlin wipes the whole
    // allocation after return, including rejected submissions.
    Ok(unsafe { std::slice::from_raw_parts(address.cast_const(), length) })
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_passphraseBegin<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    let mut accepted = None;
    let packet = catch_unwind(AssertUnwindSafe(|| {
        let result = vault_passphrase_context_begin();
        if result.status == VaultNativeStatus::Ok {
            accepted = Some(result.context);
        }
        native_packet(&env, result.status, &result.context.bytes).unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut());
    if packet.is_null()
        && let Some(context) = accepted
    {
        let _ = vault_passphrase_context_cancel(context);
    }
    packet
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_passphraseSubmit<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    context: JByteArray<'local>,
    first: JByteBuffer<'local>,
    first_length: jint,
    confirmation: JByteBuffer<'local>,
    confirmation_length: jint,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        let context = native_token(&env, &context)?;
        let first = direct_passphrase(&env, &first, first_length)?;
        let confirmation = direct_passphrase(&env, &confirmation, confirmation_length)?;
        // SAFETY: Both direct slices remain live until the native input overlay
        // wipes them after this call. Rust copies only into zeroizing owners.
        Ok::<_, VaultNativeStatus>(unsafe {
            vault_passphrase_context_submit(
                context,
                first.as_ptr(),
                first.len(),
                confirmation.as_ptr(),
                confirmation.len(),
            )
        })
    }))
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(|status| status) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_passphrasePrepare<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    context: JByteArray<'local>,
    payload: JByteBuffer<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        let context = native_token(&env, &context)?;
        let payload = direct_payload(&env, &payload)?;
        // SAFETY: This exact protected record is borrowed synchronously; its
        // native platform owner retires the buffer before context commit.
        Ok::<_, VaultNativeStatus>(unsafe {
            vault_custody_passphrase_context_prepare(context, payload.as_ptr(), payload.len())
        })
    }))
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(|status| status) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_passphraseCommit<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    context: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &context)
            .map(|token| vault_passphrase_context_commit(token))
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(VaultNativeStatus::Internal) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_passphraseCancel<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    context: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &context)
            .map(|token| vault_passphrase_context_cancel(token))
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(VaultNativeStatus::Internal) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_passphraseCloseBegin<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    let mut accepted = None;
    let packet = catch_unwind(AssertUnwindSafe(|| {
        // Allocate the JVM destination before changing native selection. The
        // fixed-size encode below needs no further application allocation.
        let output = match env.new_byte_array(36) {
            Ok(output) => output,
            Err(_) => return ptr::null_mut(),
        };
        let result = vault_passphrase_context_close_begin();
        if result.status == VaultNativeStatus::Ok {
            accepted = Some(result.close);
        }
        let mut bytes = [0u8; 36];
        bytes[..4].copy_from_slice(&(result.status as u32).to_be_bytes());
        bytes[4..].copy_from_slice(&result.close.bytes);
        let bytes = bytes.map(|value| value as i8);
        match env.set_byte_array_region(&output, 0, &bytes) {
            Ok(()) => output.into_raw(),
            Err(_) => ptr::null_mut(),
        }
    }))
    .unwrap_or(ptr::null_mut());
    if packet.is_null()
        && let Some(close) = accepted
    {
        // Attempt only exact-owner retirement. Pending remains unavailable;
        // the platform must report a cleanup fault and drain its lifetime
        // before treating this as closed. A stale delivery must never reset
        // an unrelated replacement viewing identity.
        let _ = vault_passphrase_context_close_commit(close);
    }
    packet
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_passphraseCloseCommit<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    close: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &close)
            .map(|token| vault_passphrase_context_close_commit(token))
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(VaultNativeStatus::Internal) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_passphraseStatus<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = vault_passphrase_context_status();
        native_packet(&env, result.status, &result.kind.to_be_bytes()).unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_viewingInstallBegin<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = vault_viewing_install_begin();
        native_packet(&env, result.status, &result.install.bytes).unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultViewingInstallPrepare<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    install: JByteArray<'local>,
    payload: JByteBuffer<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        let install = match native_token(&env, &install) {
            Ok(install) => install,
            Err(status) => return status as jint,
        };
        match direct_payload(&env, &payload) {
            // SAFETY: The direct native buffer remains live through the call.
            Ok(payload) => unsafe {
                vault_custody_viewing_install_prepare(install, payload.as_ptr(), payload.len())
                    as jint
            },
            Err(status) => status as jint,
        }
    }))
    .unwrap_or(VaultNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_viewingInstallCommit<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    install: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &install)
            .map(|install| vault_viewing_install_commit(install))
            .unwrap_or_else(|status| status) as jint
    }))
    .unwrap_or(VaultNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_viewingInstallCancel<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    install: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &install)
            .map(|install| vault_viewing_install_cancel(install))
            .unwrap_or_else(|status| status) as jint
    }))
    .unwrap_or(VaultNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_viewingInvalidate(
    _env: JNIEnv<'_>,
    _object: JObject<'_>,
) -> jint {
    vault_viewing_invalidate() as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_viewingStatus(
    _env: JNIEnv<'_>,
    _object: JObject<'_>,
) -> jint {
    vault_viewing_status() as jint
}

fn spend_scan_packet(env: &JNIEnv<'_>, result: VaultSpendScanResult) -> jbyteArray {
    let mut payload = Zeroizing::new(Vec::with_capacity(40));
    payload.extend_from_slice(&result.handle.bytes);
    payload.extend_from_slice(&result.unique_fragments.to_be_bytes());
    payload.extend_from_slice(&result.expected_fragments.to_be_bytes());
    native_packet(env, result.status, &payload).unwrap_or_else(|_| {
        if result.status == VaultNativeStatus::Ok || result.status == VaultNativeStatus::Pending {
            let _ = vault_native_cancel_handle(result.handle);
        }
        ptr::null_mut()
    })
}

fn spend_phase_packet(env: &JNIEnv<'_>, result: VaultSpendPhaseResult) -> jbyteArray {
    let mut output = [0u8; 12];
    output[..4].copy_from_slice(&result.phase.to_be_bytes());
    output[4..8].copy_from_slice(&result.lifetime_kind.to_be_bytes());
    output[8..].copy_from_slice(&result.remaining_ms.to_be_bytes());
    native_packet(env, result.status, &output).unwrap_or(ptr::null_mut())
}

fn rollback_packet(env: &JNIEnv<'_>, result: VaultNativeRollbackResult) -> jbyteArray {
    let mut output = [0u8; 8];
    output[..4].copy_from_slice(&result.lifetime_kind.to_be_bytes());
    output[4..].copy_from_slice(&result.remaining_ms.to_be_bytes());
    native_packet(env, result.status, &output).unwrap_or(ptr::null_mut())
}

fn spend_binding(bytes: &[u8]) -> Result<VaultSpendBinding, VaultNativeStatus> {
    if bytes.len() != 7 * HANDLE_BYTES {
        return Err(VaultNativeStatus::InvalidInput);
    }
    let chunk = |offset| {
        bytes[offset..offset + HANDLE_BYTES]
            .try_into()
            .map_err(|_| VaultNativeStatus::InvalidInput)
    };
    Ok(VaultSpendBinding {
        handle: VaultNativeToken { bytes: chunk(0)? },
        request_id: chunk(32)?,
        request_digest: chunk(64)?,
        account_commitment: chunk(96)?,
        review_hash: chunk(128)?,
        effect_hash: chunk(160)?,
        shielded_sighash: chunk(192)?,
    })
}

fn append_spend_binding(output: &mut Vec<u8>, binding: &VaultSpendBinding) {
    output.extend_from_slice(&binding.handle.bytes);
    output.extend_from_slice(&binding.request_id);
    output.extend_from_slice(&binding.request_digest);
    output.extend_from_slice(&binding.account_commitment);
    output.extend_from_slice(&binding.review_hash);
    output.extend_from_slice(&binding.effect_hash);
    output.extend_from_slice(&binding.shielded_sighash);
}

fn independent_batch_binding(bytes: &[u8]) -> Result<VaultNativeBatchBinding, VaultNativeStatus> {
    if bytes.len() != 3 * HANDLE_BYTES {
        return Err(VaultNativeStatus::InvalidInput);
    }
    let chunk = |offset| {
        bytes[offset..offset + HANDLE_BYTES]
            .try_into()
            .map_err(|_| VaultNativeStatus::InvalidInput)
    };
    Ok(VaultNativeBatchBinding {
        handle: VaultNativeToken { bytes: chunk(0)? },
        batch_digest: chunk(32)?,
        review_hash: chunk(64)?,
    })
}

fn append_independent_batch_binding(output: &mut Vec<u8>, binding: &VaultNativeBatchBinding) {
    output.extend_from_slice(&binding.handle.bytes);
    output.extend_from_slice(&binding.batch_digest);
    output.extend_from_slice(&binding.review_hash);
}

fn address_bytes(
    env: &JNIEnv<'_>,
    array: &JByteArray<'_>,
    maximum: usize,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    let count = env
        .get_array_length(array)
        .map_err(|_| VaultNativeStatus::InvalidInput)? as usize;
    if !(1..=maximum).contains(&count) {
        return Err(VaultNativeStatus::InvalidInput);
    }
    env.convert_byte_array(array)
        .map(Zeroizing::new)
        .map_err(|_| VaultNativeStatus::InvalidInput)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_roundScanBegin<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        round_scan_packet(&env, vault_custody_round_scan_begin())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_unifiedScanBegin<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        qr_lifetime_lease_packet(&env, vault_unified_scan_begin(), |neutral| {
            vault_native_cancel_handle(neutral)
        })
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_unifiedScanAdoptAddress<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    neutral: JByteArray<'local>,
    address: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let neutral = match native_token(&env, &neutral) {
            Ok(value) => value,
            Err(status) => {
                return qr_lifetime_lease_packet(
                    &env,
                    VaultQrLifetimeLeaseResult::failure(status),
                    |_| VaultNativeStatus::InvalidHandle,
                );
            }
        };
        let result = match address_bytes(
            &env,
            &address,
            vault_core::address_check::MAX_SCANNED_ADDRESS_BYTES,
        ) {
            // SAFETY: The bounded zeroizing copy remains immutable through return.
            Ok(address) => unsafe {
                vault_unified_scan_adopt_address(neutral, address.as_ptr(), address.len())
            },
            Err(status) => VaultQrLifetimeLeaseResult::failure(status),
        };
        qr_lifetime_lease_packet(&env, result, |selected| {
            vault_native_cancel_handle(selected)
        })
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_unifiedScanAdoptRound<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    neutral: JByteArray<'local>,
    fragment: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let neutral = match native_token(&env, &neutral) {
            Ok(value) => value,
            Err(status) => {
                return round_scan_packet(&env, VaultRoundScanResult::error(status));
            }
        };
        let Ok(length) = env.get_array_length(&fragment) else {
            return ptr::null_mut();
        };
        if length <= 0 || length as usize > vault_protocol::MAX_UR_FRAGMENT_BYTES {
            // SAFETY: Invalid bounds are rejected before the null region is read.
            return round_scan_packet(&env, unsafe {
                vault_unified_scan_adopt_round(neutral, ptr::null(), length.max(0) as usize)
            });
        }
        let Ok(fragment) = env.convert_byte_array(&fragment).map(Zeroizing::new) else {
            return ptr::null_mut();
        };
        // SAFETY: The bounded zeroizing copy remains immutable through return.
        round_scan_packet(&env, unsafe {
            vault_unified_scan_adopt_round(neutral, fragment.as_ptr(), fragment.len())
        })
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_unifiedScanAdoptSpend<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    neutral: JByteArray<'local>,
    fragment: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let neutral = match native_token(&env, &neutral) {
            Ok(value) => value,
            Err(status) => return spend_scan_packet(&env, VaultSpendScanResult::failure(status)),
        };
        let Ok(length) = env.get_array_length(&fragment) else {
            return ptr::null_mut();
        };
        if length <= 0 || length as usize > vault_protocol::MAX_UR_FRAGMENT_BYTES {
            // SAFETY: Invalid bounds are rejected before the null region is read.
            return spend_scan_packet(&env, unsafe {
                vault_unified_scan_adopt_spend(neutral, ptr::null(), length.max(0) as usize)
            });
        }
        let Ok(fragment) = env.convert_byte_array(&fragment).map(Zeroizing::new) else {
            return ptr::null_mut();
        };
        // SAFETY: The bounded zeroizing copy remains immutable through return.
        spend_scan_packet(&env, unsafe {
            vault_unified_scan_adopt_spend(neutral, fragment.as_ptr(), fragment.len())
        })
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_roundScanFrame<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    scan: JByteArray<'local>,
    fragment: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let scan = match native_token(&env, &scan) {
            Ok(scan) => scan,
            Err(status) => {
                return native_packet(&env, status, &[0; 52]).unwrap_or(ptr::null_mut());
            }
        };
        let Ok(length) = env.get_array_length(&fragment) else {
            return ptr::null_mut();
        };
        if length <= 0 || length as usize > vault_protocol::MAX_UR_FRAGMENT_BYTES {
            return round_scan_packet(&env, unsafe {
                vault_round_scan_frame(scan, ptr::null(), length.max(0) as usize)
            });
        }
        let Ok(fragment) = env.convert_byte_array(&fragment) else {
            return ptr::null_mut();
        };
        // SAFETY: The owned public UR fragment remains readable through the call.
        round_scan_packet(&env, unsafe {
            vault_round_scan_frame(scan, fragment.as_ptr(), fragment.len())
        })
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_roundScanStatus<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    scan: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| match native_token(&env, &scan) {
        Ok(scan) => round_status_packet(&env, vault_round_scan_status(scan)),
        Err(status) => native_packet(&env, status, &[0; 20]).unwrap_or(ptr::null_mut()),
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_roundCameraStopped<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    scan: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| match native_token(&env, &scan) {
        Ok(scan) => {
            let result = vault_round_camera_stopped(scan);
            let status = result.status;
            let packet = round_hidden_packet(&env, result);
            if packet.is_null() && status == VaultNativeStatus::Ok {
                let _ = vault_round_cancel_intake(scan);
            }
            packet
        }
        Err(status) => native_packet(&env, status, &[0; 40]).unwrap_or(ptr::null_mut()),
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_roundAcknowledgeHidden<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    hidden: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| match native_token(&env, &hidden) {
        Ok(hidden) => round_hidden_outcome_packet(&env, vault_round_acknowledge_hidden(hidden)),
        Err(status) => native_packet(&env, status, &[0; 172]).unwrap_or(ptr::null_mut()),
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultRoundReview<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    review: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let review = match native_token(&env, &review) {
            Ok(review) => review,
            Err(status) => {
                return native_packet(&env, status, &[0; 72]).unwrap_or(ptr::null_mut());
            }
        };
        let result = NativeRoundReviewBuffer(vault_custody_round_review(review));
        let mut output = Zeroizing::new(Vec::new());
        output.extend_from_slice(&result.0.review.bytes);
        output.extend_from_slice(&result.0.review_binding);
        output.extend_from_slice(&result.0.lifetime_kind.to_be_bytes());
        output.extend_from_slice(&result.0.remaining_ms.to_be_bytes());
        if result.0.status == VaultNativeStatus::Ok {
            if result.0.review_json.data.is_null()
                || result.0.review_json.len == 0
                || result.0.review_json.len > MAX_OUTPUT_BYTES
            {
                return ptr::null_mut();
            }
            if output.try_reserve_exact(result.0.review_json.len).is_err() {
                return ptr::null_mut();
            }
            // SAFETY: The guarded result owns this allocation until return.
            output.extend_from_slice(unsafe {
                std::slice::from_raw_parts(result.0.review_json.data, result.0.review_json.len)
            });
        }
        native_packet(&env, result.0.status, &output).unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_roundApproveObserved<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    review: JByteArray<'local>,
    observed_binding: JByteArray<'local>,
    terminal_cancel: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let review = match native_token(&env, &review) {
            Ok(review) => review,
            Err(status) => {
                return native_packet(&env, status, &[0; 40]).unwrap_or(ptr::null_mut());
            }
        };
        let observed_binding = match fixed_bytes::<32>(&env, &observed_binding) {
            Ok(binding) => binding,
            Err(status) => {
                return native_packet(&env, status, &[0; 40]).unwrap_or(ptr::null_mut());
            }
        };
        let terminal_cancel = match native_token(&env, &terminal_cancel) {
            Ok(terminal_cancel) => Zeroizing::new(terminal_cancel.bytes),
            Err(status) => {
                return native_packet(&env, status, &[0; 40]).unwrap_or(ptr::null_mut());
            }
        };
        // SAFETY: The exact-size owned binding remains readable through the call.
        let result = unsafe {
            vault_round_approve(review, observed_binding.as_ptr(), observed_binding.len())
        };
        let status = result.status;
        let packet = round_lease_packet(&env, result);
        if packet.is_null() && status == VaultNativeStatus::Ok {
            let _ = vault_round_terminal_cancel(VaultNativeToken {
                bytes: *terminal_cancel,
            });
        }
        packet
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_roundRollback<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    lease: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = native_token(&env, &lease)
            .map(|lease| vault_round_rollback(lease))
            .unwrap_or_else(VaultNativeRollbackResult::failure);
        rollback_packet(&env, result)
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultRoundFinish<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    lease: JByteArray<'local>,
    terminal_cancel: JByteArray<'local>,
    authenticated: JByteBuffer<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let lease = match native_token(&env, &lease) {
            Ok(lease) => lease,
            Err(status) => {
                return native_packet(&env, status, &[0; 72]).unwrap_or(ptr::null_mut());
            }
        };
        let terminal_cancel = match native_token(&env, &terminal_cancel) {
            Ok(terminal_cancel) => Zeroizing::new(terminal_cancel.bytes),
            Err(status) => {
                return native_packet(&env, status, &[0; 72]).unwrap_or(ptr::null_mut());
            }
        };
        let protected_record = match direct_payload(&env, &authenticated) {
            Ok(protected_record) => protected_record,
            Err(status) => {
                return native_packet(&env, status, &[0; 72]).unwrap_or(ptr::null_mut());
            }
        };
        // SAFETY: The direct buffer remains readable through the call.
        let result = unsafe {
            vault_custody_round_finish(lease, protected_record.as_ptr(), protected_record.len())
        };
        let status = result.status;
        let packet = round_response_packet(&env, result);
        if packet.is_null() && status == VaultNativeStatus::Ok {
            let _ = vault_round_terminal_cancel(VaultNativeToken {
                bytes: *terminal_cancel,
            });
        }
        packet
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_roundRedisplay<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    display: JByteArray<'local>,
    acknowledgement: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let display = match native_token(&env, &display) {
            Ok(display) => display,
            Err(status) => return native_packet(&env, status, &[0; 8]).unwrap_or(ptr::null_mut()),
        };
        let acknowledgement = match native_token(&env, &acknowledgement) {
            Ok(acknowledgement) => acknowledgement,
            Err(status) => return native_packet(&env, status, &[0; 8]).unwrap_or(ptr::null_mut()),
        };
        let result = NativeRoundDisplayBuffer(vault_round_redisplay(VaultRoundResponseHandle {
            display,
            acknowledgement,
        }));
        let mut output = Zeroizing::new(Vec::new());
        output.extend_from_slice(&result.0.lifetime_kind.to_be_bytes());
        output.extend_from_slice(&result.0.remaining_ms.to_be_bytes());
        if result.0.status == VaultNativeStatus::Ok {
            if result.0.metadata_json.data.is_null()
                || result.0.metadata_json.len == 0
                || result.0.metadata_json.len > MAX_OUTPUT_BYTES
            {
                return ptr::null_mut();
            }
            if output
                .try_reserve_exact(result.0.metadata_json.len)
                .is_err()
            {
                return ptr::null_mut();
            }
            // SAFETY: The guarded result owns this allocation until return.
            output.extend_from_slice(unsafe {
                std::slice::from_raw_parts(result.0.metadata_json.data, result.0.metadata_json.len)
            });
        }
        native_packet(&env, result.0.status, &output).unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_roundResponseFrame<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    display: JByteArray<'local>,
    acknowledgement: JByteArray<'local>,
    index: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let display = match native_token(&env, &display) {
            Ok(display) => display,
            Err(status) => return native_packet(&env, status, &[0; 20]).unwrap_or(ptr::null_mut()),
        };
        let acknowledgement = match native_token(&env, &acknowledgement) {
            Ok(acknowledgement) => acknowledgement,
            Err(status) => return native_packet(&env, status, &[0; 20]).unwrap_or(ptr::null_mut()),
        };
        let Ok(index) = u32::try_from(index) else {
            return native_packet(&env, VaultNativeStatus::InvalidInput, &[0; 20])
                .unwrap_or(ptr::null_mut());
        };
        let result = NativeRoundFrameBuffer(vault_round_response_frame(
            VaultRoundResponseHandle {
                display,
                acknowledgement,
            },
            index,
        ));
        let mut output = Zeroizing::new(Vec::new());
        output.extend_from_slice(&result.0.index.to_be_bytes());
        output.extend_from_slice(&result.0.frame_count.to_be_bytes());
        output.extend_from_slice(&result.0.side.to_be_bytes());
        output.extend_from_slice(&result.0.lifetime_kind.to_be_bytes());
        output.extend_from_slice(&result.0.remaining_ms.to_be_bytes());
        if result.0.status == VaultNativeStatus::Ok {
            if result.0.modules.data.is_null()
                || result.0.modules.len == 0
                || result.0.modules.len > MAX_OUTPUT_BYTES
            {
                return ptr::null_mut();
            }
            if output.try_reserve_exact(result.0.modules.len).is_err() {
                return ptr::null_mut();
            }
            // SAFETY: The guarded result owns this allocation until return.
            output.extend_from_slice(unsafe {
                std::slice::from_raw_parts(result.0.modules.data, result.0.modules.len)
            });
        }
        native_packet(&env, result.0.status, &output).unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_roundCancelIntake<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    scan: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &scan)
            .map(|scan| vault_round_cancel_intake(scan))
            .unwrap_or_else(|status| status) as jint
    }))
    .unwrap_or(VaultNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_roundConcealRequest<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    request_retire: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &request_retire)
            .map(|request_retire| vault_round_conceal_request(request_retire))
            .unwrap_or_else(|status| status) as jint
    }))
    .unwrap_or(VaultNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_roundTerminalCancel<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    terminal_cancel: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &terminal_cancel)
            .map(|terminal_cancel| vault_round_terminal_cancel(terminal_cancel))
            .unwrap_or_else(|status| status) as jint
    }))
    .unwrap_or(VaultNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_spendScanBegin<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        spend_scan_packet(&env, vault_spend_scan_begin())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_spendScanFrame<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    handle: JByteArray<'local>,
    fragment: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(handle) = native_token(&env, &handle) else {
            return ptr::null_mut();
        };
        let Ok(length) = env.get_array_length(&fragment) else {
            return ptr::null_mut();
        };
        if length <= 0 || length as usize > vault_protocol::MAX_UR_FRAGMENT_BYTES {
            // SAFETY: Out-of-range lengths are not read. Reuse exact-owner
            // retirement without allocating or copying an oversized array.
            return spend_scan_packet(&env, unsafe {
                vault_spend_scan_frame(handle, ptr::null(), length.max(0) as usize)
            });
        }
        let Ok(fragment) = env.convert_byte_array(&fragment) else {
            return ptr::null_mut();
        };
        // SAFETY: The owned public UR fragment remains live through the call.
        spend_scan_packet(&env, unsafe {
            vault_spend_scan_frame(handle, fragment.as_ptr(), fragment.len())
        })
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_spendCameraStopped<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    handle: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &handle)
            .map(|handle| vault_spend_camera_stopped(handle))
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(VaultNativeStatus::Internal) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_spendPhase<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| match native_token(&env, &token) {
        Ok(token) => spend_phase_packet(&env, vault_spend_phase(token)),
        Err(status) => spend_phase_packet(
            &env,
            VaultSpendPhaseResult {
                status,
                phase: 0,
                lifetime_kind: 0,
                remaining_ms: 0,
            },
        ),
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_spendRequestProfile<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &token)
            .map(|token| vault_request_profile(token))
            .unwrap_or(0) as jint
    }))
    .unwrap_or(0)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultSpendReview<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    handle: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(handle) = native_token(&env, &handle) else {
            return ptr::null_mut();
        };
        let result = vault_custody_spend_review(handle);
        let result = NativeReviewBuffer(result);
        let mut output = Zeroizing::new(Vec::new());
        if result.0.status == VaultNativeStatus::Ok {
            if result.0.review_json.data.is_null()
                || result.0.review_json.len == 0
                || result.0.review_json.len > 128 * 1024
            {
                let _ = vault_native_cancel_handle(result.0.binding.handle);
                return ptr::null_mut();
            }
            append_spend_binding(&mut output, &result.0.binding);
            // SAFETY: The guarded result owns this allocation until return.
            output.extend_from_slice(unsafe {
                std::slice::from_raw_parts(result.0.review_json.data, result.0.review_json.len)
            });
        }
        native_packet(&env, result.0.status, &output).unwrap_or_else(|_| {
            if result.0.status == VaultNativeStatus::Ok {
                let _ = vault_native_cancel_handle(result.0.binding.handle);
            }
            ptr::null_mut()
        })
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultIndependentBatchReview<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    handle: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(handle) = native_token(&env, &handle) else {
            return ptr::null_mut();
        };
        let result =
            NativeIndependentBatchReviewBuffer(vault_custody_independent_batch_review(handle));
        let mut output = Zeroizing::new(Vec::new());
        if result.0.status == VaultNativeStatus::Ok {
            if result.0.review_json.data.is_null()
                || result.0.review_json.len == 0
                || result.0.review_json.len > 128 * 1024
            {
                let _ = vault_native_cancel_handle(result.0.binding.handle);
                return ptr::null_mut();
            }
            append_independent_batch_binding(&mut output, &result.0.binding);
            // SAFETY: The guarded result owns this allocation until return.
            output.extend_from_slice(unsafe {
                std::slice::from_raw_parts(result.0.review_json.data, result.0.review_json.len)
            });
        }
        native_packet(&env, result.0.status, &output).unwrap_or_else(|_| {
            if result.0.status == VaultNativeStatus::Ok {
                let _ = vault_native_cancel_handle(result.0.binding.handle);
            }
            ptr::null_mut()
        })
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_spendBegin<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    binding: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let bytes = match fixed_bytes::<224>(&env, &binding) {
            Ok(bytes) => bytes,
            Err(status) => return native_packet(&env, status, &[]).unwrap_or(ptr::null_mut()),
        };
        let result = match spend_binding(&bytes) {
            Ok(binding) => vault_spend_begin(binding),
            Err(status) => VaultNativeLeaseResult::failure(status),
        };
        native_packet(&env, result.status, &result.lease.bytes).unwrap_or_else(|_| {
            if result.status == VaultNativeStatus::Ok {
                let _ = vault_spend_abort(result.lease);
            }
            ptr::null_mut()
        })
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_spendBeginIndependentBatch<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    binding: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let bytes = match fixed_bytes::<96>(&env, &binding) {
            Ok(bytes) => bytes,
            Err(status) => return native_packet(&env, status, &[]).unwrap_or(ptr::null_mut()),
        };
        let result = match independent_batch_binding(&bytes) {
            Ok(binding) => vault_native_begin_independent_batch(binding),
            Err(status) => VaultNativeLeaseResult::failure(status),
        };
        native_packet(&env, result.status, &result.lease.bytes).unwrap_or_else(|_| {
            if result.status == VaultNativeStatus::Ok {
                let _ = vault_native_abort(result.lease, 3);
            }
            ptr::null_mut()
        })
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_spendRollback<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    lease: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = native_token(&env, &lease)
            .map(|lease| vault_spend_rollback(lease))
            .unwrap_or_else(VaultNativeRollbackResult::failure);
        rollback_packet(&env, result)
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultSpendFinish<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    lease: JByteArray<'local>,
    payload: JByteBuffer<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(lease) = native_token(&env, &lease) else {
            return ptr::null_mut();
        };
        let result = match direct_payload(&env, &payload) {
            // SAFETY: The direct native buffer remains live through the call.
            Ok(payload) => unsafe {
                vault_custody_spend_finish(lease, payload.as_ptr(), payload.len())
            },
            Err(status) => VaultNativeFinishResult::failure(status),
        };
        buffer_packet(&env, result)
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultIndependentBatchFinish<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    lease: JByteArray<'local>,
    payload: JByteBuffer<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(lease) = native_token(&env, &lease) else {
            return ptr::null_mut();
        };
        let result = match direct_payload(&env, &payload) {
            // SAFETY: Native custody owns and clears the borrowed record.
            Ok(payload) => unsafe { vault_native_finish(lease, payload.as_ptr(), payload.len()) },
            Err(status) => {
                let _ = vault_native_abort(lease, 3);
                VaultNativeFinishResult::failure(status)
            }
        };
        buffer_packet(&env, result)
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_spendRenderResponse<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    lease: JByteArray<'local>,
    response: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(lease) = native_token(&env, &lease) else {
            return ptr::null_mut();
        };
        let Ok(length) = env.get_array_length(&response) else {
            return ptr::null_mut();
        };
        if length <= 0 || length as usize > vault_protocol::MAX_ENVELOPE_BYTES {
            let status = if length <= 0 {
                VaultNativeStatus::InvalidInput
            } else {
                VaultNativeStatus::ResponseLimit
            };
            return native_packet(&env, status, &[]).unwrap_or(ptr::null_mut());
        }
        let Ok(response) = env.convert_byte_array(&response).map(Zeroizing::new) else {
            return ptr::null_mut();
        };
        // SAFETY: The owned response remains live through the native call.
        let result = NativeDisplayBuffer(unsafe {
            vault_spend_render_response(lease, response.as_ptr(), response.len())
        });
        let bytes = if result.0.status == VaultNativeStatus::Ok {
            if result.0.display.data.is_null()
                || result.0.display.len == 0
                || result.0.display.len > 192 * 1024
            {
                return ptr::null_mut();
            }
            // SAFETY: The guarded result owns this allocation until return.
            unsafe { std::slice::from_raw_parts(result.0.display.data, result.0.display.len) }
        } else {
            &[]
        };
        native_packet(&env, result.0.status, bytes).unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_renderNativeResponse<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    lease: JByteArray<'local>,
    response: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(lease) = native_token(&env, &lease) else {
            return ptr::null_mut();
        };
        let Ok(length) = env.get_array_length(&response) else {
            return ptr::null_mut();
        };
        if length <= 0 || length as usize > vault_protocol::MAX_ENVELOPE_BYTES {
            let status = if length <= 0 {
                VaultNativeStatus::InvalidInput
            } else {
                VaultNativeStatus::ResponseLimit
            };
            return display_packet(
                &env,
                VaultNativeDisplayResult {
                    status,
                    display: VaultMobileBuffer::empty(),
                    lifetime_kind: 0,
                    remaining_ms: 0,
                },
            );
        }
        let Ok(response) = env.convert_byte_array(&response).map(Zeroizing::new) else {
            return ptr::null_mut();
        };
        // SAFETY: The bounded owned response stays immutable through the call.
        display_packet(&env, unsafe {
            vault_native_render_response(lease, response.as_ptr(), response.len())
        })
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_spendStatus<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    lease: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &lease)
            .map(|lease| vault_spend_status(lease))
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(VaultNativeStatus::Internal) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_spendAbort<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    lease: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &lease)
            .map(|lease| vault_spend_abort(lease))
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(VaultNativeStatus::Internal) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_beginPhraseReveal<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = vault_phrase_reveal_begin();
        phrase_api::deliver_phrase_packet(
            result.status,
            result.handle,
            &result.handle.bytes,
            |status, packet| native_packet(&env, status, packet),
            |handle| vault_native_cancel_handle(handle),
        )
        .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_revealVaultPhrase<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    handle: JByteArray<'local>,
    payload: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(handle) = native_token(&env, &handle) else {
            return ptr::null_mut();
        };
        let mut words = Zeroizing::new([0u8; 48]);
        let status = match fixed_bytes::<PAYLOAD_BYTES>(&env, &payload) {
            // SAFETY: Separate exact owned input and output outlive this call.
            Ok(payload) => unsafe {
                vault_custody_reveal_phrase(
                    handle,
                    payload.as_ptr(),
                    payload.len(),
                    words.as_mut_ptr(),
                    words.len(),
                )
            },
            Err(status) => status,
        };
        // Both the temporary packet and words are zeroized after JNI copies
        // into its native-only Java array. The Kotlin owner must erase that copy.
        phrase_api::deliver_phrase_packet(
            status,
            handle,
            words.as_slice(),
            |status, packet| native_packet(&env, status, packet),
            |handle| vault_native_cancel_handle(handle),
        )
        .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_beginAddressScan<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        qr_lifetime_lease_packet(&env, vault_address_scan_begin(), |handle| {
            vault_native_cancel_handle(handle)
        })
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_classifyAddressCandidate<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    address: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let maximum = vault_core::address_check::MAX_ADDRESS_RECOGNITION_BYTES;
        let result = match env.get_array_length(&address) {
            Ok(count) if count as usize > maximum => {
                address_api::VaultAddressClassificationResult::failure(
                    VaultNativeStatus::ResourceLimit,
                )
            }
            _ => match address_bytes(&env, &address, maximum) {
                // SAFETY: Bounded zeroizing address storage outlives the native call.
                Ok(bytes) => unsafe {
                    vault_address_classify_candidate(bytes.as_ptr(), bytes.len())
                },
                Err(status) => address_api::VaultAddressClassificationResult::failure(status),
            },
        };
        let mut packet = Zeroizing::new([0u8; 16]);
        for (index, value) in [
            result.category,
            result.detected_network,
            result.address_kind,
            result.receiver_mask,
        ]
        .into_iter()
        .enumerate()
        {
            packet[index * 4..index * 4 + 4].copy_from_slice(&value.to_be_bytes());
        }
        native_packet(&env, result.status, packet.as_slice()).unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_verifyVaultAddress<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    handle: JByteArray<'local>,
    address: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(handle) = native_token(&env, &handle) else {
            return ptr::null_mut();
        };
        let result = match address_bytes(
            &env,
            &address,
            vault_core::address_check::MAX_SCANNED_ADDRESS_BYTES,
        ) {
            // SAFETY: The owned zeroizing input remains immutable through return.
            Ok(address) => unsafe {
                vault_custody_verify_address(handle, address.as_ptr(), address.len())
            },
            Err(status) => address_api::VaultAddressVerificationResult::failure(status),
        };
        address_api::deliver_address_result(
            result,
            handle,
            |status, packet| native_packet(&env, status, packet),
            |handle| vault_native_cancel_handle(handle),
        )
        .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultBeginReviewScan<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = vault_custody_begin_review_scan();
        vault_api::deliver_scan_handle(
            result,
            |status, handle| native_packet(&env, status, handle),
            |handle| vault_native_cancel_handle(handle),
        )
        .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultBeginMultipleRecipientReviewScan<
    'local,
>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = vault_custody_begin_multiple_recipient_review_scan();
        vault_api::deliver_scan_handle(
            result,
            |status, handle| native_packet(&env, status, handle),
            |handle| vault_native_cancel_handle(handle),
        )
        .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultBeginIndependentBatchReviewScan<
    'local,
>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = vault_custody_begin_independent_batch_review_scan();
        vault_api::deliver_scan_handle(
            result,
            |status, handle| native_packet(&env, status, handle),
            |handle| vault_native_cancel_handle(handle),
        )
        .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_cancelNativeHandle<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    handle: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &handle)
            .map(|handle| vault_native_cancel_handle(handle))
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(VaultNativeStatus::Internal) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultValidate<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    payload: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        match fixed_bytes::<PAYLOAD_BYTES>(&env, &payload) {
            // SAFETY: The zeroizing array remains valid for the borrowed call.
            Ok(bytes) => unsafe { vault_custody_validate(bytes.as_ptr(), bytes.len()) },
            Err(status) => status,
        }
    }))
    .unwrap_or(VaultNativeStatus::Internal) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultNetworkStatus<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    payload: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        match fixed_bytes::<PAYLOAD_BYTES>(&env, &payload) {
            // SAFETY: The zeroizing array remains valid for the borrowed call.
            Ok(bytes) => unsafe { vault_custody_network_status(bytes.as_ptr(), bytes.len()) },
            Err(status) => status,
        }
    }))
    .unwrap_or(VaultNativeStatus::Internal) as jint
}

fn buffer_packet(env: &JNIEnv<'_>, result: VaultNativeFinishResult) -> jbyteArray {
    let result = NativeBuffer(result);
    let bytes = if result.0.status == VaultNativeStatus::Ok {
        if result.0.response.data.is_null() || result.0.response.len > MAX_OUTPUT_BYTES {
            return ptr::null_mut();
        }
        // SAFETY: The guarded result owns this live allocation.
        unsafe { std::slice::from_raw_parts(result.0.response.data, result.0.response.len) }
    } else {
        &[]
    };
    native_packet(env, result.0.status, bytes).unwrap_or(ptr::null_mut())
}

fn display_packet(env: &JNIEnv<'_>, result: VaultNativeDisplayResult) -> jbyteArray {
    let result = NativeDisplayBuffer(result);
    let mut output = Zeroizing::new(Vec::new());
    output.extend_from_slice(&result.0.lifetime_kind.to_be_bytes());
    output.extend_from_slice(&result.0.remaining_ms.to_be_bytes());
    if result.0.status == VaultNativeStatus::Ok {
        if result.0.display.data.is_null()
            || result.0.display.len == 0
            || result.0.display.len > display::MAX_DISPLAY_BYTES
        {
            return ptr::null_mut();
        }
        // SAFETY: The guarded result owns this allocation until return.
        output.extend_from_slice(unsafe {
            std::slice::from_raw_parts(result.0.display.data, result.0.display.len)
        });
    }
    native_packet(env, result.0.status, &output).unwrap_or(ptr::null_mut())
}

fn lease_packet(env: &JNIEnv<'_>, result: VaultNativeLeaseResult) -> jbyteArray {
    native_packet(env, result.status, &result.lease.bytes).unwrap_or_else(|_| {
        if result.status == VaultNativeStatus::Ok {
            vault_custody_abort(result.lease);
        }
        ptr::null_mut()
    })
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultDictionary<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        buffer_packet(&env, vault_custody_dictionary())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultCreate<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        lease_packet(&env, vault_custody_create())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultCreateDice<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        lease_packet(&env, vault_custody_create_dice())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultDiceBaseWords<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
) -> jbyteArray {
    token_buffer(&env, &token, |token| vault_custody_dice_base_words(token))
}

fn dice_count_result(result: VaultDiceMutationResult) -> VaultNativeFinishResult {
    if result.status == VaultNativeStatus::Ok {
        VaultNativeFinishResult {
            status: result.status,
            response: into_buffer(result.count.to_be_bytes().to_vec()),
        }
    } else {
        VaultNativeFinishResult::failure(result.status)
    }
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultDiceAppend<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
    face: jint,
) -> jbyteArray {
    token_buffer(&env, &token, |token| {
        dice_count_result(vault_custody_dice_append(token, face as u32))
    })
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultDiceUndo<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
) -> jbyteArray {
    token_buffer(&env, &token, |token| {
        dice_count_result(vault_custody_dice_undo(token))
    })
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultDiceFinish<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &token)
            .map(|token| vault_custody_dice_finish(token))
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(VaultNativeStatus::Internal) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultRestore<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    input: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| match fixed_bytes::<48>(&env, &input) {
        // SAFETY: The zeroizing array remains valid for the borrowed call.
        Ok(bytes) => lease_packet(&env, unsafe {
            vault_custody_restore(bytes.as_ptr(), bytes.len())
        }),
        Err(status) => native_packet(&env, status, &[]).unwrap_or(ptr::null_mut()),
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultCompleteRestore<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
) -> jbyteArray {
    token_buffer(&env, &token, |token| vault_custody_complete_restore(token))
}

fn token_buffer(
    env: &JNIEnv<'_>,
    token: &JByteArray<'_>,
    action: impl FnOnce(VaultNativeToken) -> VaultNativeFinishResult,
) -> jbyteArray {
    let mut accepted = None;
    let result = catch_unwind(AssertUnwindSafe(|| {
        let token = native_token(env, token)?;
        accepted = Some(token);
        Ok::<_, VaultNativeStatus>(buffer_packet(env, action(token)))
    }));
    match result {
        Ok(Ok(bytes)) if !bytes.is_null() => bytes,
        result => {
            if let Some(token) = accepted {
                vault_custody_abort(token);
            }
            let status = match result {
                Ok(Err(status)) => status,
                _ => VaultNativeStatus::Internal,
            };
            native_packet(env, status, &[]).unwrap_or(ptr::null_mut())
        }
    }
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultWords<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
) -> jbyteArray {
    token_buffer(&env, &token, |token| vault_custody_words(token))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultChallenge<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
) -> jbyteArray {
    token_buffer(&env, &token, |token| vault_custody_challenge(token))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultCheckConfirmation<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
    answers: JByteArray<'local>,
) -> jlong {
    let result = catch_unwind(AssertUnwindSafe(|| {
        let token = native_token(&env, &token)?;
        let bytes = fixed_bytes::<6>(&env, &answers)?;
        // SAFETY: The zeroizing array is valid and unchanged for this call.
        Ok::<_, VaultNativeStatus>(unsafe {
            vault_custody_check_confirmation(token, bytes.as_ptr(), bytes.len())
        })
    }))
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(|status| VaultBackupCheckResult {
        status,
        attempts_remaining: 0,
    });
    ((u64::from(result.status as u32) << 32) | u64::from(result.attempts_remaining)) as jlong
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultConfirm<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
    answers: JByteArray<'local>,
) -> jbyteArray {
    token_buffer(&env, &token, |token| {
        match fixed_bytes::<6>(&env, &answers) {
            // SAFETY: The zeroizing array remains valid for the borrowed call.
            Ok(bytes) => unsafe { vault_custody_confirm(token, bytes.as_ptr(), bytes.len()) },
            Err(status) => {
                vault_custody_abort(token);
                VaultNativeFinishResult::failure(status)
            }
        }
    })
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultAbort<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &token)
            .map(|token| vault_custody_abort(token))
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(VaultNativeStatus::Internal) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultExportBegin<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    kind: jint,
    intent: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = if kind < 0 {
            VaultQrLifetimeLeaseResult::failure(VaultNativeStatus::InvalidInput)
        } else {
            match fixed_bytes::<32>(&env, &intent) {
                // SAFETY: The fixed native intent remains live for this call.
                Ok(bytes) => unsafe {
                    vault_custody_export_begin(kind as u32, bytes.as_ptr(), bytes.len())
                },
                Err(status) => VaultQrLifetimeLeaseResult::failure(status),
            }
        };
        qr_lifetime_lease_packet(&env, result, |lease| vault_custody_export_cancel(lease))
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultExportFinish<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    lease: JByteArray<'local>,
) -> jbyteArray {
    let mut accepted = None;
    let packet = catch_unwind(AssertUnwindSafe(|| {
        let lease = match native_token(&env, &lease) {
            Ok(lease) => lease,
            Err(status) => {
                return native_packet(&env, status, &[]).unwrap_or(ptr::null_mut());
            }
        };
        accepted = Some(lease);
        let result = vault_custody_export_finish(lease);
        buffer_packet(&env, result)
    }))
    .unwrap_or(ptr::null_mut());
    if packet.is_null()
        && let Some(lease) = accepted
    {
        // A failed JNI delivery must not leave this exact owner live. A late
        // cancel cannot reset a replacement owner admitted after finish.
        let _ = vault_custody_export_cancel(lease);
    }
    packet
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultExportCancel<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    lease: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| match native_token(&env, &lease) {
        Ok(lease) => vault_custody_export_cancel(lease),
        Err(status) => status,
    }))
    .unwrap_or(VaultNativeStatus::Internal) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_urMessageType<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    fragment: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(length) = env.get_array_length(&fragment) else {
            return vault_protocol::UrMessageType::Unknown as jint;
        };
        if length <= 0 {
            return vault_protocol::UrMessageType::Unknown as jint;
        }
        let read_len = (length as usize).min(vault_protocol::MAX_UR_TYPE_HEADER_BYTES);
        let mut prefix = [0_i8; vault_protocol::MAX_UR_TYPE_HEADER_BYTES];
        if env
            .get_byte_array_region(&fragment, 0, &mut prefix[..read_len])
            .is_err()
        {
            return vault_protocol::UrMessageType::Unknown as jint;
        }
        let prefix = prefix.map(|byte| byte as u8);
        crate::native_ur_message_type(&prefix[..read_len]) as jint
    }))
    .unwrap_or(vault_protocol::UrMessageType::Unknown as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultRenderAccount<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    account: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(length) = env.get_array_length(&account) else {
            return ptr::null_mut();
        };
        if length <= 0 || length as usize > display::MAX_ACCOUNT_BYTES {
            let status = if length <= 0 {
                VaultNativeStatus::InvalidInput
            } else {
                VaultNativeStatus::ResourceLimit
            };
            return display_packet(
                &env,
                VaultNativeDisplayResult {
                    status,
                    display: VaultMobileBuffer::empty(),
                    lifetime_kind: 0,
                    remaining_ms: 0,
                },
            );
        }
        let Ok(account) = env.convert_byte_array(&account).map(Zeroizing::new) else {
            return ptr::null_mut();
        };
        // SAFETY: The owned account bytes remain live through the native call.
        display_packet(&env, unsafe {
            vault_custody_render_account(account.as_ptr(), account.len())
        })
    }))
    .unwrap_or(ptr::null_mut())
}

/// Publish one enumerated fixed vault filename using Android API 30's atomic
/// no-replace rename. App SELinux policy prohibits hard links.
/// Status: 0 published, 1 target exists, 2 unsupported, 3 storage/input failure.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_publishVaultFile<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    directory: JByteArray<'local>,
    temporary: JByteArray<'local>,
    target: jint,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        let bounded = |array: &JByteArray<'_>, maximum| {
            let length = env.get_array_length(array).ok()?;
            if length <= 0 || length as usize > maximum {
                return None;
            }
            env.convert_byte_array(array).ok()
        };
        let Some(directory) = bounded(&directory, 4096) else {
            return 3;
        };
        let Some(temporary) = bounded(&temporary, 128) else {
            return 3;
        };
        let Some(target) = VaultPublishTarget::parse(target, &temporary) else {
            return 3;
        };
        if !directory.starts_with(b"/") {
            return 3;
        }
        let (Ok(directory), Ok(temporary)) = (CString::new(directory), CString::new(temporary))
        else {
            return 3;
        };
        publish_vault_file(&directory, &temporary, target).unwrap_or(3)
    }))
    .unwrap_or(3)
}

#[derive(Clone, Copy)]
enum VaultPublishTarget {
    Record,
    Expectation,
    PendingCreation,
}

impl VaultPublishTarget {
    fn parse(wire: jint, temporary: &[u8]) -> Option<Self> {
        let (target, prefix, middle_suffix) = match wire {
            1 => (Self::Record, b".vault-".as_slice(), b".tmp".as_slice()),
            2 => (
                Self::Expectation,
                b".expected-".as_slice(),
                b".tmp".as_slice(),
            ),
            3 => (
                Self::PendingCreation,
                b".creation-".as_slice(),
                b".prepare.tmp".as_slice(),
            ),
            _ => return None,
        };
        if !temporary.starts_with(prefix)
            || !temporary.ends_with(middle_suffix)
            || temporary.len() <= prefix.len() + middle_suffix.len()
            || !temporary[prefix.len()..temporary.len() - middle_suffix.len()]
                .iter()
                .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_'))
        {
            return None;
        }
        Some(target)
    }

    fn name(self) -> &'static std::ffi::CStr {
        match self {
            Self::Record => c"vault.bin",
            Self::Expectation => c"vault.expected",
            Self::PendingCreation => c"vault.creation.pending",
        }
    }

    fn size(self) -> u64 {
        match self {
            Self::Record => 119,
            Self::Expectation => 16,
            Self::PendingCreation => 247,
        }
    }
}

fn publish_vault_file(
    directory: &CString,
    temporary: &CString,
    target: VaultPublishTarget,
) -> Option<jint> {
    // SAFETY: Both C strings are bounded, NUL-terminated and live through the
    // call. Owned Files close each successfully opened descriptor exactly once.
    let directory_fd = unsafe {
        libc::open(
            directory.as_ptr(),
            libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
        )
    };
    if directory_fd < 0 {
        return None;
    }
    let directory = unsafe { File::from_raw_fd(directory_fd) };
    let source_fd = unsafe {
        libc::openat(
            directory.as_raw_fd(),
            temporary.as_ptr(),
            libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
        )
    };
    if source_fd < 0 {
        return None;
    }
    let source = unsafe { File::from_raw_fd(source_fd) };
    let metadata = source.metadata().ok()?;
    if !metadata.is_file()
        || metadata.len() != target.size()
        || metadata.nlink() != 1
        || metadata.uid() != unsafe { libc::getuid() }
        || metadata.mode() & 0o077 != 0
    {
        return None;
    }
    // The same opened directory anchors both names. An existing regular file,
    // directory or symlink is preserved by the kernel, without a check/use race.
    let result = unsafe {
        libc::renameat2(
            directory.as_raw_fd(),
            temporary.as_ptr(),
            directory.as_raw_fd(),
            target.name().as_ptr(),
            libc::RENAME_NOREPLACE as libc::c_uint,
        )
    };
    if result == 0 {
        return Some(0);
    }
    Some(match std::io::Error::last_os_error().raw_os_error() {
        Some(libc::EEXIST) => 1,
        Some(libc::ENOSYS | libc::EOPNOTSUPP | libc::EINVAL) => 2,
        _ => 3,
    })
}

// Runtime network control carries only opaque tokens and public namespace metadata.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_networkState(
    env: JNIEnv<'_>,
    _object: JObject<'_>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let value = vault_network_state();
        let mut bytes = [0u8; 12];
        bytes[..4].copy_from_slice(&value.network.to_be_bytes());
        bytes[4..].copy_from_slice(&value.epoch.to_be_bytes());
        native_packet(&env, value.status, &bytes).unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_networkBindCurrent(
    env: JNIEnv<'_>,
    _object: JObject<'_>,
    generation: JByteArray<'_>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        match fixed_bytes::<32>(&env, &generation) {
            Ok(bytes) => {
                (unsafe { vault_network_bind_current(bytes.as_ptr(), bytes.len()) }) as jint
            }
            Err(status) => status as jint,
        }
    }))
    .unwrap_or(VaultNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_networkSwitchBegin(
    env: JNIEnv<'_>,
    _object: JObject<'_>,
    target: jint,
    generation: JByteArray<'_>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = (|| {
            if target < 0 {
                return Err(VaultNativeStatus::InvalidInput);
            }
            let bytes = fixed_bytes::<32>(&env, &generation)?;
            Ok(unsafe { vault_network_switch_begin(target as u32, bytes.as_ptr(), bytes.len()) })
        })();
        let (status, token, requires_read) = match result {
            Ok(value) => (value.status, value.token, value.requires_read),
            Err(status) => (status, VaultNativeToken { bytes: [0; 32] }, 0),
        };
        let mut bytes = [0u8; 36];
        bytes[..32].copy_from_slice(&token.bytes);
        bytes[32..].copy_from_slice(&requires_read.to_be_bytes());
        native_packet(&env, status, &bytes).unwrap_or_else(|_| {
            if status == VaultNativeStatus::Ok {
                let _ = vault_network_switch_cancel(token);
            }
            ptr::null_mut()
        })
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_networkSwitchPrepare(
    env: JNIEnv<'_>,
    _object: JObject<'_>,
    token: JByteArray<'_>,
    payload: JByteArray<'_>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        let token = match native_token(&env, &token) {
            Ok(value) => value,
            Err(status) => return status as jint,
        };
        match fixed_bytes::<PAYLOAD_BYTES>(&env, &payload) {
            Ok(bytes) => {
                (unsafe { vault_network_switch_prepare(token, bytes.as_ptr(), bytes.len()) })
                    as jint
            }
            Err(status) => status as jint,
        }
    }))
    .unwrap_or(VaultNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_networkSwitchCommit(
    env: JNIEnv<'_>,
    _object: JObject<'_>,
    token: JByteArray<'_>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| match native_token(&env, &token) {
        Ok(value) => vault_network_switch_commit(value) as jint,
        Err(status) => status as jint,
    }))
    .unwrap_or(VaultNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_networkSwitchCancel(
    env: JNIEnv<'_>,
    _object: JObject<'_>,
    token: JByteArray<'_>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| match native_token(&env, &token) {
        Ok(value) => vault_network_switch_cancel(value) as jint,
        Err(status) => status as jint,
    }))
    .unwrap_or(VaultNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_networkWalletRemoved(
    _env: JNIEnv<'_>,
    _object: JObject<'_>,
) -> jint {
    vault_network_wallet_removed() as jint
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;

    fn hidden_outcome(outcome: u32, terminal: [u8; 32]) -> VaultRoundHiddenAcknowledgeResult {
        VaultRoundHiddenAcknowledgeResult {
            status: VaultNativeStatus::Ok,
            outcome,
            review: VaultNativeToken { bytes: [1; 32] },
            request_retire: VaultNativeToken { bytes: [2; 32] },
            terminal_cancel: VaultNativeToken { bytes: terminal },
            response: VaultRoundResponseHandle {
                display: VaultNativeToken { bytes: [0; 32] },
                acknowledgement: VaultNativeToken { bytes: [0; 32] },
            },
            lifetime_kind: qr_lifetime::QR_LIFETIME_UNTIMED,
            remaining_ms: 0,
        }
    }

    #[test]
    fn failed_hidden_replacement_delivery_cancels_the_exact_terminal_owner() {
        let cancelled = Cell::new(None);
        let terminal = [0x3d; 32];
        let packet = round_hidden_outcome_packet_with(
            hidden_outcome(3, terminal),
            |_, _| Err(VaultNativeStatus::Internal),
            |token| {
                cancelled.set(Some(token.bytes));
                VaultNativeStatus::Ok
            },
        );
        assert!(packet.is_null());
        assert_eq!(cancelled.get(), Some(terminal));
    }

    #[test]
    fn failed_hidden_replay_delivery_does_not_cancel_the_retained_owner() {
        let cancelled = Cell::new(false);
        let packet = round_hidden_outcome_packet_with(
            hidden_outcome(2, [0; 32]),
            |_, _| Err(VaultNativeStatus::Internal),
            |_| {
                cancelled.set(true);
                VaultNativeStatus::Ok
            },
        );
        assert!(packet.is_null());
        assert!(!cancelled.get());
    }
}
