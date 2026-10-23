//! Direct JNI recovery access; no Flutter channel exposes these methods.

use super::*;
use crate::android::{fixed_bytes, native_packet, native_token};
use jni::{
    JNIEnv,
    objects::{JByteArray, JByteBuffer, JObject},
    sys::{jbyteArray, jint},
};
use seal_core::native_vault::PAYLOAD_BYTES;
use std::{
    ffi::CString,
    fs::File,
    os::fd::{AsRawFd, FromRawFd},
    os::unix::fs::MetadataExt,
};

static REMOVAL_FILES: crate::vault_files::VaultFileOwners =
    crate::vault_files::VaultFileOwners::new();

fn qr_lifetime_policy_packet(env: &JNIEnv<'_>, result: SealQrLifetimePolicyResult) -> jbyteArray {
    let mut payload = [0_u8; 12];
    payload[..4].copy_from_slice(&result.lifetime_kind.to_be_bytes());
    payload[4..].copy_from_slice(&result.revision.to_be_bytes());
    native_packet(env, result.status, &payload).unwrap_or(ptr::null_mut())
}

fn qr_lifetime_lease_packet(
    env: &JNIEnv<'_>,
    result: SealQrLifetimeLeaseResult,
    cancel: impl FnOnce(SealNativeToken) -> SealNativeStatus,
) -> jbyteArray {
    let mut payload = [0_u8; 40];
    payload[..32].copy_from_slice(&result.lease.bytes);
    payload[32..36].copy_from_slice(&result.lifetime_kind.to_be_bytes());
    payload[36..].copy_from_slice(&result.remaining_ms.to_be_bytes());
    let delivered = catch_unwind(AssertUnwindSafe(|| {
        native_packet(env, result.status, &payload)
    }))
    .unwrap_or(Err(SealNativeStatus::Internal));
    if delivered.is_err() && result.status == SealNativeStatus::Ok {
        let cleaned = catch_unwind(AssertUnwindSafe(|| cancel(result.lease)))
            .unwrap_or(SealNativeStatus::Internal);
        if !matches!(
            cleaned,
            SealNativeStatus::Ok
                | SealNativeStatus::Expired
                | SealNativeStatus::InvalidHandle
                | SealNativeStatus::InvalidLease
        ) {
            return ptr::null_mut();
        }
    }
    delivered.unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_qrLifetimePolicy<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        qr_lifetime_policy_packet(&env, seal_qr_lifetime_policy())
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
            SealQrLifetimePolicyResult {
                status: SealNativeStatus::InvalidInput,
                lifetime_kind: 0,
                revision: 0,
            }
        } else {
            seal_qr_lifetime_policy_set(lifetime_kind as u32)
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
                .map_err(|_| SealNativeStatus::InvalidInput)?;
            if !(1..=4096).contains(&length) {
                return Err(SealNativeStatus::InvalidInput);
            }
            let bytes = env
                .convert_byte_array(&directory)
                .map_err(|_| SealNativeStatus::InvalidInput)?;
            let path = CString::new(bytes).map_err(|_| SealNativeStatus::InvalidInput)?;
            REMOVAL_FILES.begin(path)
        })();
        let (status, token) = match opened {
            Ok(token) => (SealNativeStatus::Ok, token),
            Err(status) => (status, [0; 32]),
        };
        match native_packet(&env, status, &token) {
            Ok(packet) => packet,
            Err(_) => {
                if status == SealNativeStatus::Ok {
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
            return SealNativeStatus::InvalidInput as jint;
        }
        REMOVAL_FILES.step(&token.bytes, stage as u32) as jint
    }))
    .unwrap_or(SealNativeStatus::Internal as jint)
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
    .unwrap_or(SealNativeStatus::Internal as jint)
}

struct NativeBuffer(SealNativeFinishResult);
impl Drop for NativeBuffer {
    fn drop(&mut self) {
        // SAFETY: The native entry point allocated this buffer exactly once.
        let buffer = std::mem::replace(&mut self.0.response, SealMobileBuffer::empty());
        unsafe { seal_mobile_free(buffer) };
    }
}

struct NativeReviewBuffer(SealSpendReviewResult);
impl Drop for NativeReviewBuffer {
    fn drop(&mut self) {
        let buffer = std::mem::replace(&mut self.0.review_json, SealMobileBuffer::empty());
        // SAFETY: The schema-2 review entry point allocated this buffer once.
        unsafe { seal_mobile_free(buffer) };
    }
}

struct NativeDisplayBuffer(SealNativeDisplayResult);
impl Drop for NativeDisplayBuffer {
    fn drop(&mut self) {
        let buffer = std::mem::replace(&mut self.0.display, SealMobileBuffer::empty());
        // SAFETY: The schema-2 display entry point allocated this buffer once.
        unsafe { seal_mobile_free(buffer) };
    }
}

struct NativeRoundReviewBuffer(SealRoundReviewResult);
impl Drop for NativeRoundReviewBuffer {
    fn drop(&mut self) {
        let buffer = std::mem::replace(&mut self.0.review_json, SealMobileBuffer::empty());
        // SAFETY: The round review entry point allocated this buffer once.
        unsafe { seal_mobile_free(buffer) };
    }
}

struct NativeRoundDisplayBuffer(SealRoundDisplayResult);
impl Drop for NativeRoundDisplayBuffer {
    fn drop(&mut self) {
        let buffer = std::mem::replace(&mut self.0.response_json, SealMobileBuffer::empty());
        // SAFETY: The round redisplay entry point allocated this buffer once.
        unsafe { seal_mobile_free(buffer) };
    }
}

fn direct_payload<'local>(
    env: &JNIEnv<'local>,
    buffer: &JByteBuffer<'local>,
) -> Result<&'local [u8], SealNativeStatus> {
    let capacity = env
        .get_direct_buffer_capacity(buffer)
        .map_err(|_| SealNativeStatus::InvalidInput)?;
    if capacity != PAYLOAD_BYTES {
        return Err(SealNativeStatus::InvalidInput);
    }
    let address = env
        .get_direct_buffer_address(buffer)
        .map_err(|_| SealNativeStatus::InvalidInput)?;
    if address.is_null() {
        return Err(SealNativeStatus::InvalidInput);
    }
    // SAFETY: JNI keeps this direct buffer live, and the native input owner
    // keeps its bytes unchanged without concurrent mutation through this call.
    Ok(unsafe { std::slice::from_raw_parts(address.cast_const(), capacity) })
}

fn append_round_response(output: &mut Vec<u8>, response: SealRoundResponseHandle) {
    output.extend_from_slice(&response.display.bytes);
    output.extend_from_slice(&response.acknowledgement.bytes);
}

fn round_scan_packet(env: &JNIEnv<'_>, result: SealRoundScanResult) -> jbyteArray {
    let mut output = [0u8; 52];
    output[..32].copy_from_slice(&result.scan.bytes);
    output[32..36].copy_from_slice(&result.unique_fragments.to_be_bytes());
    output[36..40].copy_from_slice(&result.expected_fragments.to_be_bytes());
    output[40..44].copy_from_slice(&result.lifetime_kind.to_be_bytes());
    output[44..48].copy_from_slice(&result.remaining_ms.to_be_bytes());
    output[48..52].copy_from_slice(&result.frame_state.to_be_bytes());
    native_packet(env, result.status, &output).unwrap_or_else(|_| {
        if result.status == SealNativeStatus::Ok || result.status == SealNativeStatus::Pending {
            let _ = seal_round_cancel_intake(result.scan);
        }
        ptr::null_mut()
    })
}

fn round_status_packet(env: &JNIEnv<'_>, result: SealRoundScanStatusResult) -> jbyteArray {
    let mut output = [0u8; 20];
    output[..4].copy_from_slice(&result.phase.to_be_bytes());
    output[4..8].copy_from_slice(&result.unique_fragments.to_be_bytes());
    output[8..12].copy_from_slice(&result.expected_fragments.to_be_bytes());
    output[12..16].copy_from_slice(&result.lifetime_kind.to_be_bytes());
    output[16..20].copy_from_slice(&result.remaining_ms.to_be_bytes());
    native_packet(env, result.status, &output).unwrap_or(ptr::null_mut())
}

fn round_hidden_packet(env: &JNIEnv<'_>, result: SealRoundHiddenResult) -> jbyteArray {
    let mut output = [0u8; 40];
    output[..32].copy_from_slice(&result.hidden.bytes);
    output[32..36].copy_from_slice(&result.lifetime_kind.to_be_bytes());
    output[36..].copy_from_slice(&result.remaining_ms.to_be_bytes());
    native_packet(env, result.status, &output).unwrap_or(ptr::null_mut())
}

fn round_hidden_outcome_packet(
    env: &JNIEnv<'_>,
    result: SealRoundHiddenAcknowledgeResult,
) -> jbyteArray {
    round_hidden_outcome_packet_with(
        result,
        |status, output| native_packet(env, status, output),
        |terminal| seal_round_terminal_cancel(terminal),
    )
}

fn round_hidden_outcome_packet_with(
    result: SealRoundHiddenAcknowledgeResult,
    deliver: impl FnOnce(SealNativeStatus, &[u8]) -> Result<jbyteArray, SealNativeStatus>,
    cancel: impl FnOnce(SealNativeToken) -> SealNativeStatus,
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
        if result.status == SealNativeStatus::Ok && matches!(result.outcome, 1 | 3) {
            let _ = cancel(result.terminal_cancel);
        }
        ptr::null_mut()
    })
}

fn round_lease_packet(env: &JNIEnv<'_>, result: SealRoundLeaseResult) -> jbyteArray {
    let mut output = Zeroizing::new(Vec::with_capacity(40));
    output.extend_from_slice(&result.lease.bytes);
    output.extend_from_slice(&result.lifetime_kind.to_be_bytes());
    output.extend_from_slice(&result.remaining_ms.to_be_bytes());
    native_packet(env, result.status, &output).unwrap_or(ptr::null_mut())
}

fn round_response_packet(env: &JNIEnv<'_>, result: SealRoundResponseResult) -> jbyteArray {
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
) -> Result<&'local [u8], SealNativeStatus> {
    let length = usize::try_from(length).map_err(|_| SealNativeStatus::InvalidInput)?;
    if length > seal_core::passphrase::MAX_RAW_PASSPHRASE_BYTES {
        return Err(SealNativeStatus::ResourceLimit);
    }
    let capacity = env
        .get_direct_buffer_capacity(buffer)
        .map_err(|_| SealNativeStatus::InvalidInput)?;
    if length > capacity {
        return Err(SealNativeStatus::InvalidInput);
    }
    if length == 0 {
        return Ok(&[]);
    }
    let address = env
        .get_direct_buffer_address(buffer)
        .map_err(|_| SealNativeStatus::InvalidInput)?;
    if address.is_null() {
        return Err(SealNativeStatus::InvalidInput);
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
        let result = seal_passphrase_context_begin();
        if result.status == SealNativeStatus::Ok {
            accepted = Some(result.context);
        }
        native_packet(&env, result.status, &result.context.bytes).unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut());
    if packet.is_null()
        && let Some(context) = accepted
    {
        let _ = seal_passphrase_context_cancel(context);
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
        Ok::<_, SealNativeStatus>(unsafe {
            seal_passphrase_context_submit(
                context,
                first.as_ptr(),
                first.len(),
                confirmation.as_ptr(),
                confirmation.len(),
            )
        })
    }))
    .unwrap_or(Err(SealNativeStatus::Internal))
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
        Ok::<_, SealNativeStatus>(unsafe {
            seal_vault_passphrase_context_prepare(context, payload.as_ptr(), payload.len())
        })
    }))
    .unwrap_or(Err(SealNativeStatus::Internal))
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
            .map(|token| seal_passphrase_context_commit(token))
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(SealNativeStatus::Internal) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_passphraseCancel<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    context: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &context)
            .map(|token| seal_passphrase_context_cancel(token))
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(SealNativeStatus::Internal) as jint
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
        let result = seal_passphrase_context_close_begin();
        if result.status == SealNativeStatus::Ok {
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
        let _ = seal_passphrase_context_close_commit(close);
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
            .map(|token| seal_passphrase_context_close_commit(token))
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(SealNativeStatus::Internal) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_passphraseStatus<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = seal_passphrase_context_status();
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
        let result = seal_viewing_install_begin();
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
                seal_vault_viewing_install_prepare(install, payload.as_ptr(), payload.len()) as jint
            },
            Err(status) => status as jint,
        }
    }))
    .unwrap_or(SealNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_viewingInstallCommit<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    install: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &install)
            .map(|install| seal_viewing_install_commit(install))
            .unwrap_or_else(|status| status) as jint
    }))
    .unwrap_or(SealNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_viewingInstallCancel<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    install: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &install)
            .map(|install| seal_viewing_install_cancel(install))
            .unwrap_or_else(|status| status) as jint
    }))
    .unwrap_or(SealNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_viewingInvalidate(
    _env: JNIEnv<'_>,
    _object: JObject<'_>,
) -> jint {
    seal_viewing_invalidate() as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_viewingStatus(
    _env: JNIEnv<'_>,
    _object: JObject<'_>,
) -> jint {
    seal_viewing_status() as jint
}

fn spend_scan_packet(env: &JNIEnv<'_>, result: SealSpendScanResult) -> jbyteArray {
    let mut payload = Zeroizing::new(Vec::with_capacity(40));
    payload.extend_from_slice(&result.handle.bytes);
    payload.extend_from_slice(&result.unique_fragments.to_be_bytes());
    payload.extend_from_slice(&result.expected_fragments.to_be_bytes());
    native_packet(env, result.status, &payload).unwrap_or_else(|_| {
        if result.status == SealNativeStatus::Ok || result.status == SealNativeStatus::Pending {
            let _ = seal_native_cancel_handle(result.handle);
        }
        ptr::null_mut()
    })
}

fn spend_phase_packet(env: &JNIEnv<'_>, result: SealSpendPhaseResult) -> jbyteArray {
    let mut output = [0u8; 12];
    output[..4].copy_from_slice(&result.phase.to_be_bytes());
    output[4..8].copy_from_slice(&result.lifetime_kind.to_be_bytes());
    output[8..].copy_from_slice(&result.remaining_ms.to_be_bytes());
    native_packet(env, result.status, &output).unwrap_or(ptr::null_mut())
}

fn rollback_packet(env: &JNIEnv<'_>, result: SealNativeRollbackResult) -> jbyteArray {
    let mut output = [0u8; 8];
    output[..4].copy_from_slice(&result.lifetime_kind.to_be_bytes());
    output[4..].copy_from_slice(&result.remaining_ms.to_be_bytes());
    native_packet(env, result.status, &output).unwrap_or(ptr::null_mut())
}

fn spend_binding(bytes: &[u8]) -> Result<SealSpendBinding, SealNativeStatus> {
    if bytes.len() != 7 * HANDLE_BYTES {
        return Err(SealNativeStatus::InvalidInput);
    }
    let chunk = |offset| {
        bytes[offset..offset + HANDLE_BYTES]
            .try_into()
            .map_err(|_| SealNativeStatus::InvalidInput)
    };
    Ok(SealSpendBinding {
        handle: SealNativeToken { bytes: chunk(0)? },
        request_id: chunk(32)?,
        request_digest: chunk(64)?,
        account_commitment: chunk(96)?,
        review_hash: chunk(128)?,
        effect_hash: chunk(160)?,
        shielded_sighash: chunk(192)?,
    })
}

fn append_spend_binding(output: &mut Vec<u8>, binding: &SealSpendBinding) {
    output.extend_from_slice(&binding.handle.bytes);
    output.extend_from_slice(&binding.request_id);
    output.extend_from_slice(&binding.request_digest);
    output.extend_from_slice(&binding.account_commitment);
    output.extend_from_slice(&binding.review_hash);
    output.extend_from_slice(&binding.effect_hash);
    output.extend_from_slice(&binding.shielded_sighash);
}

fn address_bytes(
    env: &JNIEnv<'_>,
    array: &JByteArray<'_>,
) -> Result<Zeroizing<Vec<u8>>, SealNativeStatus> {
    let count = env
        .get_array_length(array)
        .map_err(|_| SealNativeStatus::InvalidInput)? as usize;
    if !(1..=seal_core::MAX_RECEIVE_ADDRESS_BYTES).contains(&count) {
        return Err(SealNativeStatus::InvalidInput);
    }
    env.convert_byte_array(array)
        .map(Zeroizing::new)
        .map_err(|_| SealNativeStatus::InvalidInput)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_roundScanBegin<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        round_scan_packet(&env, seal_vault_round_scan_begin())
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
        if length <= 0 || length as usize > seal_protocol::MAX_UR_FRAGMENT_BYTES {
            return round_scan_packet(&env, unsafe {
                seal_round_scan_frame(scan, ptr::null(), length.max(0) as usize)
            });
        }
        let Ok(fragment) = env.convert_byte_array(&fragment) else {
            return ptr::null_mut();
        };
        // SAFETY: The owned public UR fragment remains readable through the call.
        round_scan_packet(&env, unsafe {
            seal_round_scan_frame(scan, fragment.as_ptr(), fragment.len())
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
        Ok(scan) => round_status_packet(&env, seal_round_scan_status(scan)),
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
            let result = seal_round_camera_stopped(scan);
            let status = result.status;
            let packet = round_hidden_packet(&env, result);
            if packet.is_null() && status == SealNativeStatus::Ok {
                let _ = seal_round_cancel_intake(scan);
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
        Ok(hidden) => round_hidden_outcome_packet(&env, seal_round_acknowledge_hidden(hidden)),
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
        let result = NativeRoundReviewBuffer(seal_vault_round_review(review));
        let mut output = Zeroizing::new(Vec::new());
        output.extend_from_slice(&result.0.review.bytes);
        output.extend_from_slice(&result.0.review_binding);
        output.extend_from_slice(&result.0.lifetime_kind.to_be_bytes());
        output.extend_from_slice(&result.0.remaining_ms.to_be_bytes());
        if result.0.status == SealNativeStatus::Ok {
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
            seal_round_approve(review, observed_binding.as_ptr(), observed_binding.len())
        };
        let status = result.status;
        let packet = round_lease_packet(&env, result);
        if packet.is_null() && status == SealNativeStatus::Ok {
            let _ = seal_round_terminal_cancel(SealNativeToken {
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
            .map(|lease| seal_round_rollback(lease))
            .unwrap_or_else(SealNativeRollbackResult::failure);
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
            seal_vault_round_finish(lease, protected_record.as_ptr(), protected_record.len())
        };
        let status = result.status;
        let packet = round_response_packet(&env, result);
        if packet.is_null() && status == SealNativeStatus::Ok {
            let _ = seal_round_terminal_cancel(SealNativeToken {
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
        let result = NativeRoundDisplayBuffer(seal_round_redisplay(SealRoundResponseHandle {
            display,
            acknowledgement,
        }));
        let mut output = Zeroizing::new(Vec::new());
        output.extend_from_slice(&result.0.lifetime_kind.to_be_bytes());
        output.extend_from_slice(&result.0.remaining_ms.to_be_bytes());
        if result.0.status == SealNativeStatus::Ok {
            if result.0.response_json.data.is_null()
                || result.0.response_json.len == 0
                || result.0.response_json.len > MAX_OUTPUT_BYTES
            {
                return ptr::null_mut();
            }
            if output
                .try_reserve_exact(result.0.response_json.len)
                .is_err()
            {
                return ptr::null_mut();
            }
            // SAFETY: The guarded result owns this allocation until return.
            output.extend_from_slice(unsafe {
                std::slice::from_raw_parts(result.0.response_json.data, result.0.response_json.len)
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
            .map(|scan| seal_round_cancel_intake(scan))
            .unwrap_or_else(|status| status) as jint
    }))
    .unwrap_or(SealNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_roundConcealRequest<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    request_retire: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &request_retire)
            .map(|request_retire| seal_round_conceal_request(request_retire))
            .unwrap_or_else(|status| status) as jint
    }))
    .unwrap_or(SealNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_roundTerminalCancel<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    terminal_cancel: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &terminal_cancel)
            .map(|terminal_cancel| seal_round_terminal_cancel(terminal_cancel))
            .unwrap_or_else(|status| status) as jint
    }))
    .unwrap_or(SealNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_spendScanBegin<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        spend_scan_packet(&env, seal_spend_scan_begin())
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
        if length <= 0 || length as usize > seal_protocol::MAX_UR_FRAGMENT_BYTES {
            // SAFETY: Out-of-range lengths are not read. Reuse exact-owner
            // retirement without allocating or copying an oversized array.
            return spend_scan_packet(&env, unsafe {
                seal_spend_scan_frame(handle, ptr::null(), length.max(0) as usize)
            });
        }
        let Ok(fragment) = env.convert_byte_array(&fragment) else {
            return ptr::null_mut();
        };
        // SAFETY: The owned public UR fragment remains live through the call.
        spend_scan_packet(&env, unsafe {
            seal_spend_scan_frame(handle, fragment.as_ptr(), fragment.len())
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
            .map(|handle| seal_spend_camera_stopped(handle))
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(SealNativeStatus::Internal) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_spendPhase<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| match native_token(&env, &token) {
        Ok(token) => spend_phase_packet(&env, seal_spend_phase(token)),
        Err(status) => spend_phase_packet(
            &env,
            SealSpendPhaseResult {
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
            .map(|token| seal_request_profile(token))
            .unwrap_or(0) as jint
    }))
    .unwrap_or(0)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultLinkedTexReview<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    handle: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(handle) = native_token(&env, &handle) else {
            return ptr::null_mut();
        };
        let result = seal_vault_linked_tex_review(handle);
        let accepted = result.status == SealNativeStatus::Ok;
        let packet = buffer_packet(&env, result);
        if packet.is_null() && accepted {
            let _ = seal_native_cancel_handle(handle);
        }
        packet
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultTransparentOperationReview<
    'local,
>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    handle: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(handle) = native_token(&env, &handle) else {
            return ptr::null_mut();
        };
        let result = seal_vault_transparent_operation_review(handle);
        let accepted = result.status == SealNativeStatus::Ok;
        let packet = buffer_packet(&env, result);
        if packet.is_null() && accepted {
            let _ = seal_native_cancel_handle(handle);
        }
        packet
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultLinkedTexFinish<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    lease: JByteArray<'local>,
    payload: JByteBuffer<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(lease) = native_token(&env, &lease) else {
            return ptr::null_mut();
        };
        if seal_request_profile(lease) != 2 {
            return native_packet(&env, SealNativeStatus::InvalidLease, &[])
                .unwrap_or(ptr::null_mut());
        }
        let result = match direct_payload(&env, &payload) {
            // SAFETY: Native custody owns and clears the borrowed record.
            Ok(payload) => unsafe { seal_native_finish(lease, payload.as_ptr(), payload.len()) },
            Err(status) => {
                let _ = seal_native_abort(lease, 3);
                SealNativeFinishResult::failure(status)
            }
        };
        let accepted = result.status == SealNativeStatus::Ok;
        let packet = buffer_packet(&env, result);
        if packet.is_null() && accepted {
            let _ = seal_native_abort(lease, 3);
        }
        packet
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultTransparentOperationFinish<
    'local,
>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    lease: JByteArray<'local>,
    payload: JByteBuffer<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(lease) = native_token(&env, &lease) else {
            return ptr::null_mut();
        };
        if seal_request_profile(lease) != 3 {
            return native_packet(&env, SealNativeStatus::InvalidLease, &[])
                .unwrap_or(ptr::null_mut());
        }
        let result = match direct_payload(&env, &payload) {
            // SAFETY: Native custody owns and clears the borrowed record.
            Ok(payload) => unsafe { seal_native_finish(lease, payload.as_ptr(), payload.len()) },
            Err(status) => {
                let _ = seal_native_abort(lease, 3);
                SealNativeFinishResult::failure(status)
            }
        };
        let accepted = result.status == SealNativeStatus::Ok;
        let packet = buffer_packet(&env, result);
        if packet.is_null() && accepted {
            let _ = seal_native_abort(lease, 3);
        }
        packet
    }))
    .unwrap_or(ptr::null_mut())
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
        let result = seal_vault_spend_review(handle);
        let result = NativeReviewBuffer(result);
        let mut output = Zeroizing::new(Vec::new());
        if result.0.status == SealNativeStatus::Ok {
            if result.0.review_json.data.is_null()
                || result.0.review_json.len == 0
                || result.0.review_json.len > 128 * 1024
            {
                let _ = seal_native_cancel_handle(result.0.binding.handle);
                return ptr::null_mut();
            }
            append_spend_binding(&mut output, &result.0.binding);
            // SAFETY: The guarded result owns this allocation until return.
            output.extend_from_slice(unsafe {
                std::slice::from_raw_parts(result.0.review_json.data, result.0.review_json.len)
            });
        }
        native_packet(&env, result.0.status, &output).unwrap_or_else(|_| {
            if result.0.status == SealNativeStatus::Ok {
                let _ = seal_native_cancel_handle(result.0.binding.handle);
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
            Ok(binding) => seal_spend_begin(binding),
            Err(status) => SealNativeLeaseResult::failure(status),
        };
        native_packet(&env, result.status, &result.lease.bytes).unwrap_or_else(|_| {
            if result.status == SealNativeStatus::Ok {
                let _ = seal_spend_abort(result.lease);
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
            .map(|lease| seal_spend_rollback(lease))
            .unwrap_or_else(SealNativeRollbackResult::failure);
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
                seal_vault_spend_finish(lease, payload.as_ptr(), payload.len())
            },
            Err(status) => SealNativeFinishResult::failure(status),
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
        if length <= 0 || length as usize > seal_protocol::MAX_ENVELOPE_BYTES {
            return native_packet(&env, SealNativeStatus::InvalidInput, &[])
                .unwrap_or(ptr::null_mut());
        }
        let Ok(response) = env.convert_byte_array(&response) else {
            return ptr::null_mut();
        };
        // SAFETY: The owned response remains live through the native call.
        let result = NativeDisplayBuffer(unsafe {
            seal_spend_render_response(lease, response.as_ptr(), response.len())
        });
        let bytes = if result.0.status == SealNativeStatus::Ok {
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
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_spendStatus<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    lease: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &lease)
            .map(|lease| seal_spend_status(lease))
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(SealNativeStatus::Internal) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_spendAbort<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    lease: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &lease)
            .map(|lease| seal_spend_abort(lease))
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(SealNativeStatus::Internal) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_beginPhraseReveal<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = seal_phrase_reveal_begin();
        phrase_api::deliver_phrase_packet(
            result.status,
            result.handle,
            &result.handle.bytes,
            |status, packet| native_packet(&env, status, packet),
            |handle| seal_native_cancel_handle(handle),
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
                seal_vault_reveal_phrase(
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
            |handle| seal_native_cancel_handle(handle),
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
        qr_lifetime_lease_packet(&env, seal_address_scan_begin(), |handle| {
            seal_native_cancel_handle(handle)
        })
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_validateAddressCandidate<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    address: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        match address_bytes(&env, &address) {
            // SAFETY: Bounded zeroizing address storage outlives the native call.
            Ok(bytes) => unsafe { seal_address_validate_candidate(bytes.as_ptr(), bytes.len()) },
            Err(status) => status,
        }
    }))
    .unwrap_or(SealNativeStatus::Internal) as jint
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
        let result = match address_bytes(&env, &address) {
            // SAFETY: The owned zeroizing input remains immutable through return.
            Ok(address) => unsafe {
                seal_vault_verify_address(handle, address.as_ptr(), address.len())
            },
            Err(status) => address_api::SealAddressVerificationResult::failure(status),
        };
        address_api::deliver_address_result(
            result,
            handle,
            |status, packet| native_packet(&env, status, packet),
            |handle| seal_native_cancel_handle(handle),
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
        let result = seal_vault_begin_review_scan();
        vault_api::deliver_scan_handle(
            result,
            |status, handle| native_packet(&env, status, handle),
            |handle| seal_native_cancel_handle(handle),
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
        let result = seal_vault_begin_multiple_recipient_review_scan();
        vault_api::deliver_scan_handle(
            result,
            |status, handle| native_packet(&env, status, handle),
            |handle| seal_native_cancel_handle(handle),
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
        let result = seal_vault_begin_independent_batch_review_scan();
        vault_api::deliver_scan_handle(
            result,
            |status, handle| native_packet(&env, status, handle),
            |handle| seal_native_cancel_handle(handle),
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
            .map(|handle| seal_native_cancel_handle(handle))
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(SealNativeStatus::Internal) as jint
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
            Ok(bytes) => unsafe { seal_vault_validate(bytes.as_ptr(), bytes.len()) },
            Err(status) => status,
        }
    }))
    .unwrap_or(SealNativeStatus::Internal) as jint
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
            Ok(bytes) => unsafe { seal_vault_network_status(bytes.as_ptr(), bytes.len()) },
            Err(status) => status,
        }
    }))
    .unwrap_or(SealNativeStatus::Internal) as jint
}

fn buffer_packet(env: &JNIEnv<'_>, result: SealNativeFinishResult) -> jbyteArray {
    let result = NativeBuffer(result);
    let bytes = if result.0.status == SealNativeStatus::Ok {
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

fn display_packet(env: &JNIEnv<'_>, result: SealNativeDisplayResult) -> jbyteArray {
    let result = NativeDisplayBuffer(result);
    let mut output = Zeroizing::new(Vec::new());
    output.extend_from_slice(&result.0.lifetime_kind.to_be_bytes());
    output.extend_from_slice(&result.0.remaining_ms.to_be_bytes());
    if result.0.status == SealNativeStatus::Ok {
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

fn lease_packet(env: &JNIEnv<'_>, result: SealNativeLeaseResult) -> jbyteArray {
    native_packet(env, result.status, &result.lease.bytes).unwrap_or_else(|_| {
        if result.status == SealNativeStatus::Ok {
            seal_vault_abort(result.lease);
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
        buffer_packet(&env, seal_vault_dictionary())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultCreate<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| lease_packet(&env, seal_vault_create())))
        .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultCreateDice<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        lease_packet(&env, seal_vault_create_dice())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultDiceBaseWords<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
) -> jbyteArray {
    token_buffer(&env, &token, |token| seal_vault_dice_base_words(token))
}

fn dice_count_result(result: SealDiceMutationResult) -> SealNativeFinishResult {
    if result.status == SealNativeStatus::Ok {
        SealNativeFinishResult {
            status: result.status,
            response: into_buffer(result.count.to_be_bytes().to_vec()),
        }
    } else {
        SealNativeFinishResult::failure(result.status)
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
        dice_count_result(seal_vault_dice_append(token, face as u32))
    })
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultDiceUndo<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
) -> jbyteArray {
    token_buffer(&env, &token, |token| {
        dice_count_result(seal_vault_dice_undo(token))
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
            .map(|token| seal_vault_dice_finish(token))
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(SealNativeStatus::Internal) as jint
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
            seal_vault_restore(bytes.as_ptr(), bytes.len())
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
    token_buffer(&env, &token, |token| seal_vault_complete_restore(token))
}

fn token_buffer(
    env: &JNIEnv<'_>,
    token: &JByteArray<'_>,
    action: impl FnOnce(SealNativeToken) -> SealNativeFinishResult,
) -> jbyteArray {
    let mut accepted = None;
    let result = catch_unwind(AssertUnwindSafe(|| {
        let token = native_token(env, token)?;
        accepted = Some(token);
        Ok::<_, SealNativeStatus>(buffer_packet(env, action(token)))
    }));
    match result {
        Ok(Ok(bytes)) if !bytes.is_null() => bytes,
        result => {
            if let Some(token) = accepted {
                seal_vault_abort(token);
            }
            let status = match result {
                Ok(Err(status)) => status,
                _ => SealNativeStatus::Internal,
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
    token_buffer(&env, &token, |token| seal_vault_words(token))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultChallenge<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
) -> jbyteArray {
    token_buffer(&env, &token, |token| seal_vault_challenge(token))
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
            Ok(bytes) => unsafe { seal_vault_confirm(token, bytes.as_ptr(), bytes.len()) },
            Err(status) => {
                seal_vault_abort(token);
                SealNativeFinishResult::failure(status)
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
            .map(|token| seal_vault_abort(token))
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(SealNativeStatus::Internal) as jint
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
            SealQrLifetimeLeaseResult::failure(SealNativeStatus::InvalidInput)
        } else {
            match fixed_bytes::<32>(&env, &intent) {
                // SAFETY: The fixed native intent remains live for this call.
                Ok(bytes) => unsafe {
                    seal_vault_export_begin(kind as u32, bytes.as_ptr(), bytes.len())
                },
                Err(status) => SealQrLifetimeLeaseResult::failure(status),
            }
        };
        qr_lifetime_lease_packet(&env, result, |lease| seal_vault_export_cancel(lease))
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
        let result = seal_vault_export_finish(lease);
        buffer_packet(&env, result)
    }))
    .unwrap_or(ptr::null_mut());
    if packet.is_null()
        && let Some(lease) = accepted
    {
        // A failed JNI delivery must not leave this exact owner live. A late
        // cancel cannot reset a replacement owner admitted after finish.
        let _ = seal_vault_export_cancel(lease);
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
        Ok(lease) => seal_vault_export_cancel(lease),
        Err(status) => status,
    }))
    .unwrap_or(SealNativeStatus::Internal) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultRenderPairingContext<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    pairing: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(length) = env.get_array_length(&pairing) else {
            return ptr::null_mut();
        };
        if length <= 0 || length as usize > seal_protocol::MAX_ENVELOPE_BYTES {
            return native_packet(&env, SealNativeStatus::InvalidInput, &[])
                .unwrap_or(ptr::null_mut());
        }
        let Ok(pairing) = env.convert_byte_array(&pairing).map(Zeroizing::new) else {
            return ptr::null_mut();
        };
        // SAFETY: The owned pairing bytes remain live through the native call.
        display_packet(&env, unsafe {
            seal_vault_render_pairing_context(pairing.as_ptr(), pairing.len())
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
        let value = seal_network_state();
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
                (unsafe { seal_network_bind_current(bytes.as_ptr(), bytes.len()) }) as jint
            }
            Err(status) => status as jint,
        }
    }))
    .unwrap_or(SealNativeStatus::Internal as jint)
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
                return Err(SealNativeStatus::InvalidInput);
            }
            let bytes = fixed_bytes::<32>(&env, &generation)?;
            Ok(unsafe { seal_network_switch_begin(target as u32, bytes.as_ptr(), bytes.len()) })
        })();
        let (status, token, requires_read) = match result {
            Ok(value) => (value.status, value.token, value.requires_read),
            Err(status) => (status, SealNativeToken { bytes: [0; 32] }, 0),
        };
        let mut bytes = [0u8; 36];
        bytes[..32].copy_from_slice(&token.bytes);
        bytes[32..].copy_from_slice(&requires_read.to_be_bytes());
        native_packet(&env, status, &bytes).unwrap_or_else(|_| {
            if status == SealNativeStatus::Ok {
                let _ = seal_network_switch_cancel(token);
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
                (unsafe { seal_network_switch_prepare(token, bytes.as_ptr(), bytes.len()) }) as jint
            }
            Err(status) => status as jint,
        }
    }))
    .unwrap_or(SealNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_networkSwitchCommit(
    env: JNIEnv<'_>,
    _object: JObject<'_>,
    token: JByteArray<'_>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| match native_token(&env, &token) {
        Ok(value) => seal_network_switch_commit(value) as jint,
        Err(status) => status as jint,
    }))
    .unwrap_or(SealNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_networkSwitchCancel(
    env: JNIEnv<'_>,
    _object: JObject<'_>,
    token: JByteArray<'_>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| match native_token(&env, &token) {
        Ok(value) => seal_network_switch_cancel(value) as jint,
        Err(status) => status as jint,
    }))
    .unwrap_or(SealNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_networkWalletRemoved(
    _env: JNIEnv<'_>,
    _object: JObject<'_>,
) -> jint {
    seal_network_wallet_removed() as jint
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;

    fn hidden_outcome(outcome: u32, terminal: [u8; 32]) -> SealRoundHiddenAcknowledgeResult {
        SealRoundHiddenAcknowledgeResult {
            status: SealNativeStatus::Ok,
            outcome,
            review: SealNativeToken { bytes: [1; 32] },
            request_retire: SealNativeToken { bytes: [2; 32] },
            terminal_cancel: SealNativeToken { bytes: terminal },
            response: SealRoundResponseHandle {
                display: SealNativeToken { bytes: [0; 32] },
                acknowledgement: SealNativeToken { bytes: [0; 32] },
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
            |_, _| Err(SealNativeStatus::Internal),
            |token| {
                cancelled.set(Some(token.bytes));
                SealNativeStatus::Ok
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
            |_, _| Err(SealNativeStatus::Internal),
            |_| {
                cancelled.set(true);
                SealNativeStatus::Ok
            },
        );
        assert!(packet.is_null());
        assert!(!cancelled.get());
    }
}
