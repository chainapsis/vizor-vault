//! QR scan handoff, signing rounds, address verification and account display over JNI.

use super::*;
use jni::objects::{JObject as JniObject, JString};
use jni::sys::jstring;

mod account;
mod address;
mod prepared;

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

fn append_round_response(output: &mut Vec<u8>, response: VaultRoundResponseHandle) {
    output.extend_from_slice(&response.display.bytes);
    output.extend_from_slice(&response.acknowledgement.bytes);
}

fn round_scan_packet(env: &JNIEnv<'_>, result: VaultRoundScanResult) -> jbyteArray {
    let mut output = Zeroizing::new([0u8; 44]);
    output[..32].copy_from_slice(&result.scan.bytes);
    output[32..36].copy_from_slice(&result.unique_fragments.to_be_bytes());
    output[36..40].copy_from_slice(&result.expected_fragments.to_be_bytes());
    output[40..44].copy_from_slice(&result.frame_state.to_be_bytes());
    native_packet(env, result.status, output.as_slice()).unwrap_or_else(|_| {
        if result.status == VaultNativeStatus::Ok || result.status == VaultNativeStatus::Pending {
            let _ = vault_round_cancel_intake(result.scan);
        }
        ptr::null_mut()
    })
}

fn round_hidden_packet(env: &JNIEnv<'_>, result: VaultRoundHiddenResult) -> jbyteArray {
    let mut output = Zeroizing::new([0u8; 32]);
    output[..32].copy_from_slice(&result.hidden.bytes);
    native_packet(env, result.status, output.as_slice()).unwrap_or(ptr::null_mut())
}

fn round_lease_packet(env: &JNIEnv<'_>, result: VaultRoundLeaseResult) -> jbyteArray {
    let lease = Zeroizing::new(result.lease.bytes);
    native_packet(env, result.status, lease.as_slice()).unwrap_or(ptr::null_mut())
}

fn round_response_packet(env: &JNIEnv<'_>, result: VaultRoundResponseResult) -> jbyteArray {
    let mut output = Zeroizing::new(Vec::with_capacity(64));
    append_round_response(&mut output, result.response);
    native_packet(env, result.status, &output).unwrap_or(ptr::null_mut())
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
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_roundScanBegin<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        round_scan_packet(&env, vault_custody_round_scan_begin())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_unifiedScanAdoptAddress<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        let _ = &env;
        let _ = &_object;
        vault_unified_scan_adopt_address(ticket as u64) as jint
    }))
    .unwrap_or(VaultNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_unifiedScanAdoptRound<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let _ = &_object;
        round_scan_packet(&env, vault_unified_scan_adopt_round(ticket as u64))
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_flowState<'local>(
    _env: JNIEnv<'local>,
    _object: JniObject<'local>,
    ticket: jlong,
) -> jint {
    catch_unwind(|| vault_unified_flow_state(ticket as u64) as jint)
        .unwrap_or((9 | (512 << 16)) as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_flowProgress<'local>(
    _env: JNIEnv<'local>,
    _object: JniObject<'local>,
    ticket: jlong,
) -> jlong {
    catch_unwind(|| vault_unified_flow_progress(ticket as u64) as jlong).unwrap_or(0)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_flowConsume<'local>(
    _env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    revision: jint,
) -> jint {
    catch_unwind(|| vault_flow_consume(ticket as u64, revision as u32) as jint)
        .unwrap_or(crate::viewing_api::unified_flow::FLOW_CONSUME_ABSENT as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_unifiedReport<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    report: jint,
    value: jint,
    extra: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = vault_unified_report(ticket as u64, report as u32, value as u32, extra as u32);
        session::lifecycle_packet(&env, &result)
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_flowCodeNamed<'local>(
    mut env: JNIEnv<'local>,
    _object: JniObject<'local>,
    name: JString<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(text) = env
            .get_string(&name)
            .map(|value| -> String { value.into() })
        else {
            return crate::viewing_api::unified_flow::FLOW_NAME_UNKNOWN as jint;
        };
        let bytes = text.as_bytes();
        // SAFETY: The converted JNI string bytes remain readable for this call.
        (unsafe { vault_flow_code_named(bytes.as_ptr(), bytes.len()) }) as jint
    }))
    .unwrap_or(crate::viewing_api::unified_flow::FLOW_NAME_UNKNOWN as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_flowSelectedRead<'local>(
    mut env: JNIEnv<'local>,
    _object: JniObject<'local>,
    ticket: jlong,
    id: JString<'local>,
    handle: JString<'local>,
) -> jstring {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(id) = env.get_string(&id).map(|value| -> String { value.into() }) else {
            return ptr::null_mut();
        };
        let Ok(handle) = env
            .get_string(&handle)
            .map(|value| -> String { value.into() })
        else {
            return ptr::null_mut();
        };
        let id_bytes = id.as_bytes();
        let handle_bytes = handle.as_bytes();
        // SAFETY: Both JNI byte slices remain readable during this call.
        let output = unsafe {
            vault_flow_selected_read(
                ticket as u64,
                id_bytes.as_ptr(),
                id_bytes.len(),
                handle_bytes.as_ptr(),
                handle_bytes.len(),
            )
        };
        let text = if output.data.is_null() || output.len == 0 {
            String::new()
        } else {
            // SAFETY: The Rust entry point returned this bounded allocation.
            let bytes = unsafe { std::slice::from_raw_parts(output.data, output.len) };
            let decoded = std::str::from_utf8(bytes)
                .map(str::to_owned)
                .unwrap_or_default();
            // SAFETY: The allocation is freed exactly once here after copying.
            unsafe { vault_mobile_free(output) };
            decoded
        };
        env.new_string(text)
            .map(|value| value.into_raw())
            .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

/// Excluded E2E observation of the Rust-owned selected mailbox. It keeps the
/// complete retained snapshot available after retirement for the camera/scan
/// evidence lanes without restoring a second native mailbox.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_E2ESelectedMailbox_flowSelectedObservation<
    'local,
>(
    mut env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    id: JString<'local>,
    handle: JString<'local>,
) -> jstring {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(id) = env.get_string(&id).map(|value| -> String { value.into() }) else {
            return ptr::null_mut();
        };
        let Ok(handle) = env
            .get_string(&handle)
            .map(|value| -> String { value.into() })
        else {
            return ptr::null_mut();
        };
        use crate::viewing_api::unified_flow::{
            FLOW_FLAG_CONSUMED, FLOW_FLAG_MAILBOX_ERROR, FLOW_FLAG_MAILBOX_READY,
            FLOW_FLAG_MAILBOX_RETIRED, FLOW_FLAG_MAILBOX_REVOKED, UNIFIED_PHASE_NONE,
            flow_code_name_text, vault_unified_flow_snapshot,
        };
        let state = vault_unified_flow_snapshot(ticket as u64);
        let retired = state.flags & FLOW_FLAG_MAILBOX_RETIRED != 0;
        let phase = if state.flags & FLOW_FLAG_MAILBOX_REVOKED != 0 {
            "revoked"
        } else if state.flags & FLOW_FLAG_MAILBOX_ERROR != 0 {
            "error"
        } else if state.flags & FLOW_FLAG_MAILBOX_READY != 0 {
            "scanReady"
        } else {
            "scanning"
        };
        let status = if state.phase == UNIFIED_PHASE_NONE || state.revision == 0 {
            "absent"
        } else if retired {
            "retired"
        } else {
            "snapshot"
        };
        let mut reply = serde_json::json!({
            "version": 1,
            "id": id,
            "handle": handle,
            "status": status,
            "revision": state.revision,
            "phase": phase,
            "consumed": state.flags & FLOW_FLAG_CONSUMED != 0,
            "retired": retired,
            "flowPhase": state.phase,
            "flowKind": state.kind,
            "guidance": flow_code_name_text(state.guidance),
            "detectedNetwork": state.detected_network,
        });
        if status == "snapshot" {
            if phase == "error" || phase == "revoked" {
                if phase == "error" && state.refusal != 0 {
                    reply["nativeStatus"] = serde_json::json!(state.refusal);
                } else {
                    reply["code"] = serde_json::json!(flow_code_name_text(state.guidance));
                }
            } else {
                reply["progress"] = serde_json::json!({
                    "uniqueFragments": state.unique_fragments,
                    "expectedFragments": state.expected_fragments,
                });
            }
        }
        let text = serde_json::to_string(&reply).unwrap_or_else(|_| "{}".to_owned());
        env.new_string(text)
            .map(|value| value.into_raw())
            .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_flowSelectedEvent<'local>(
    mut env: JNIEnv<'local>,
    _object: JniObject<'local>,
    ticket: jlong,
    event: JByteArray<'local>,
    handle: JString<'local>,
    progress: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(event) = env.convert_byte_array(&event) else {
            return ptr::null_mut();
        };
        let Ok(handle) = env
            .get_string(&handle)
            .map(|value| -> String { value.into() })
        else {
            return ptr::null_mut();
        };
        let handle_bytes = handle.as_bytes();
        // SAFETY: The owned event and converted handle remain readable during this call.
        let result = unsafe {
            vault_flow_selected_event(
                ticket as u64,
                event.as_ptr(),
                event.len(),
                handle_bytes.as_ptr(),
                handle_bytes.len(),
                progress as u64,
            )
        };
        session::lifecycle_packet(&env, &result)
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_flowNotice<'local>(
    env: JNIEnv<'local>,
    _object: JniObject<'local>,
    ticket: jlong,
) -> jstring {
    catch_unwind(AssertUnwindSafe(|| {
        let output = vault_flow_notice(ticket as u64);
        let text = if output.data.is_null() || output.len == 0 {
            String::from("{}")
        } else {
            // SAFETY: The Rust entry point returned this bounded allocation.
            let bytes = unsafe { std::slice::from_raw_parts(output.data, output.len) };
            let decoded = std::str::from_utf8(bytes)
                .map(str::to_owned)
                .unwrap_or_default();
            // SAFETY: The allocation is freed exactly once here after copying.
            unsafe { vault_mobile_free(output) };
            decoded
        };
        env.new_string(text)
            .map(|value| value.into_raw())
            .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_roundPhase<'local>(
    _env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jint {
    catch_unwind(|| vault_round_phase()).unwrap_or(crate::round_api::flow::ROUND_PHASE_CLOSING)
        as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_roundScanFrame<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    scan: JByteArray<'local>,
    fragment: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let scan = match native_token(&env, &scan) {
            Ok(scan) => scan,
            Err(status) => {
                return native_packet(&env, status, &[0; 44]).unwrap_or(ptr::null_mut());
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
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_roundCameraStopped<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    scan: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| match native_token(&env, &scan) {
        Ok(scan) => round_hidden_packet(&env, vault_round_camera_stopped(scan)),
        Err(status) => native_packet(&env, status, &[0; 32]).unwrap_or(ptr::null_mut()),
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_vaultRoundReview<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    review: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let review = match native_token(&env, &review) {
            Ok(review) => review,
            Err(status) => {
                return native_packet(&env, status, &[0; 64]).unwrap_or(ptr::null_mut());
            }
        };
        let result = NativeRoundReviewBuffer(vault_custody_round_review(review));
        let mut output = Zeroizing::new(Vec::new());
        output.extend_from_slice(&result.0.review.bytes);
        output.extend_from_slice(&result.0.review_binding);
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
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_roundApproveObserved<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    review: JByteArray<'local>,
    observed_binding: JByteArray<'local>,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let review = match native_token(&env, &review) {
            Ok(review) => review,
            Err(status) => {
                return native_packet(&env, status, &[0; 32]).unwrap_or(ptr::null_mut());
            }
        };
        let observed_binding = match fixed_bytes::<32>(&env, &observed_binding) {
            Ok(binding) => binding,
            Err(status) => {
                return native_packet(&env, status, &[0; 32]).unwrap_or(ptr::null_mut());
            }
        };
        // SAFETY: The exact-size owned binding remains readable through the call.
        let result = unsafe {
            vault_round_approve(
                review,
                observed_binding.as_ptr(),
                observed_binding.len(),
                now_ms as u64,
            )
        };
        round_lease_packet(&env, result)
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_vaultRoundFinish<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    lease: JByteArray<'local>,
    authenticated: JByteBuffer<'local>,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let lease = match native_token(&env, &lease) {
            Ok(lease) => lease,
            Err(status) => {
                return native_packet(&env, status, &[0; 64]).unwrap_or(ptr::null_mut());
            }
        };
        let protected_record = match direct_payload(&env, &authenticated) {
            Ok(protected_record) => protected_record,
            Err(status) => {
                return native_packet(&env, status, &[0; 64]).unwrap_or(ptr::null_mut());
            }
        };
        // SAFETY: The direct buffer remains readable through the call.
        let result = unsafe {
            vault_custody_round_finish(
                lease,
                protected_record.as_ptr(),
                protected_record.len(),
                now_ms as u64,
            )
        };
        round_response_packet(&env, result)
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_roundRedisplay<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    display: JByteArray<'local>,
    acknowledgement: JByteArray<'local>,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let display = match native_token(&env, &display) {
            Ok(display) => display,
            Err(status) => return native_packet(&env, status, &[]).unwrap_or(ptr::null_mut()),
        };
        let acknowledgement = match native_token(&env, &acknowledgement) {
            Ok(acknowledgement) => acknowledgement,
            Err(status) => return native_packet(&env, status, &[]).unwrap_or(ptr::null_mut()),
        };
        let result = NativeRoundDisplayBuffer(vault_round_redisplay(
            VaultRoundResponseHandle {
                display,
                acknowledgement,
            },
            now_ms as u64,
        ));
        let mut output = Zeroizing::new(Vec::new());
        if result.0.status == VaultNativeStatus::Ok {
            if result.0.metadata_json.data.is_null()
                || result.0.metadata_json.len == 0
                || result.0.metadata_json.len > crate::display::MAX_RESPONSE_METADATA_BYTES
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
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_roundResponseFrame<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    display: JByteArray<'local>,
    acknowledgement: JByteArray<'local>,
    index: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let display = match native_token(&env, &display) {
            Ok(display) => display,
            Err(status) => return native_packet(&env, status, &[0; 12]).unwrap_or(ptr::null_mut()),
        };
        let acknowledgement = match native_token(&env, &acknowledgement) {
            Ok(acknowledgement) => acknowledgement,
            Err(status) => return native_packet(&env, status, &[0; 12]).unwrap_or(ptr::null_mut()),
        };
        let Ok(index) = u32::try_from(index) else {
            return native_packet(&env, VaultNativeStatus::InvalidInput, &[0; 12])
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
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_urMessageType<'local>(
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
