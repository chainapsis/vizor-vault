//! QR scan handoff, signing rounds, address verification and account display over JNI.

use super::*;

mod prepared;

struct NativeDisplayBuffer(VaultNativeDisplayResult);
impl Drop for NativeDisplayBuffer {
    fn drop(&mut self) {
        let buffer = std::mem::replace(&mut self.0.display, VaultMobileBuffer::empty());
        // SAFETY: The account display entry point allocated this buffer once.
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

fn round_status_packet(env: &JNIEnv<'_>, result: VaultRoundScanStatusResult) -> jbyteArray {
    let mut output = [0u8; 12];
    output[..4].copy_from_slice(&result.phase.to_be_bytes());
    output[4..8].copy_from_slice(&result.unique_fragments.to_be_bytes());
    output[8..12].copy_from_slice(&result.expected_fragments.to_be_bytes());
    native_packet(env, result.status, &output).unwrap_or(ptr::null_mut())
}

fn round_hidden_packet(env: &JNIEnv<'_>, result: VaultRoundHiddenResult) -> jbyteArray {
    let mut output = Zeroizing::new([0u8; 32]);
    output[..32].copy_from_slice(&result.hidden.bytes);
    native_packet(env, result.status, output.as_slice()).unwrap_or(ptr::null_mut())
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
    let mut output = Zeroizing::new(Vec::with_capacity(164));
    output.extend_from_slice(&result.outcome.to_be_bytes());
    output.extend_from_slice(&result.review.bytes);
    output.extend_from_slice(&result.request_retire.bytes);
    output.extend_from_slice(&result.terminal_cancel.bytes);
    append_round_response(&mut output, result.response);
    deliver(result.status, &output).unwrap_or_else(|_| {
        if result.status == VaultNativeStatus::Ok && matches!(result.outcome, 1 | 3) {
            let _ = cancel(result.terminal_cancel);
        }
        ptr::null_mut()
    })
}

fn round_lease_packet(env: &JNIEnv<'_>, result: VaultRoundLeaseResult) -> jbyteArray {
    let mut output = Zeroizing::new(Vec::with_capacity(36));
    output.extend_from_slice(&result.lease.bytes);
    output.extend_from_slice(&result.action_remaining_ms.to_be_bytes());
    native_packet(env, result.status, &output).unwrap_or(ptr::null_mut())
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
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_unifiedScanBegin<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        owned_lease_packet(&env, vault_unified_scan_begin(), |neutral| {
            vault_native_cancel_handle(neutral)
        })
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_unifiedScanAdoptAddress<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    neutral: JByteArray<'local>,
    address: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let neutral = match native_token(&env, &neutral) {
            Ok(value) => value,
            Err(status) => {
                return owned_lease_packet(&env, VaultNativeLeaseResult::failure(status), |_| {
                    VaultNativeStatus::InvalidHandle
                });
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
            Err(status) => VaultNativeLeaseResult::failure(status),
        };
        owned_lease_packet(&env, result, |selected| {
            vault_native_cancel_handle(selected)
        })
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_unifiedScanAdoptRound<'local>(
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
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_roundScanStatus<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    scan: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| match native_token(&env, &scan) {
        Ok(scan) => round_status_packet(&env, vault_round_scan_status(scan)),
        Err(status) => native_packet(&env, status, &[0; 12]).unwrap_or(ptr::null_mut()),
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
        Ok(scan) => {
            let result = vault_round_camera_stopped(scan.clone());
            let status = result.status;
            let packet = round_hidden_packet(&env, result);
            if packet.is_null() && status == VaultNativeStatus::Ok {
                let _ = vault_round_cancel_intake(scan);
            }
            packet
        }
        Err(status) => native_packet(&env, status, &[0; 32]).unwrap_or(ptr::null_mut()),
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_roundAcknowledgeHidden<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    hidden: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| match native_token(&env, &hidden) {
        Ok(hidden) => round_hidden_outcome_packet(&env, vault_round_acknowledge_hidden(hidden)),
        Err(status) => native_packet(&env, status, &[0; 164]).unwrap_or(ptr::null_mut()),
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
    terminal_cancel: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let review = match native_token(&env, &review) {
            Ok(review) => review,
            Err(status) => {
                return native_packet(&env, status, &[0; 36]).unwrap_or(ptr::null_mut());
            }
        };
        let observed_binding = match fixed_bytes::<32>(&env, &observed_binding) {
            Ok(binding) => binding,
            Err(status) => {
                return native_packet(&env, status, &[0; 36]).unwrap_or(ptr::null_mut());
            }
        };
        let terminal_cancel = match native_token(&env, &terminal_cancel) {
            Ok(terminal_cancel) => Zeroizing::new(terminal_cancel.bytes),
            Err(status) => {
                return native_packet(&env, status, &[0; 36]).unwrap_or(ptr::null_mut());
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
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_roundRollback<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    lease: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = native_token(&env, &lease)
            .map(|lease| vault_round_rollback(lease))
            .unwrap_or_else(|status| status);
        native_packet(&env, result, &[]).unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_vaultRoundFinish<'local>(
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
                return native_packet(&env, status, &[0; 64]).unwrap_or(ptr::null_mut());
            }
        };
        let terminal_cancel = match native_token(&env, &terminal_cancel) {
            Ok(terminal_cancel) => Zeroizing::new(terminal_cancel.bytes),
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
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_roundRedisplay<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    display: JByteArray<'local>,
    acknowledgement: JByteArray<'local>,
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
        let result = NativeRoundDisplayBuffer(vault_round_redisplay(VaultRoundResponseHandle {
            display,
            acknowledgement,
        }));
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
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_roundCancelIntake<'local>(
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
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_roundConcealRequest<'local>(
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
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_roundTerminalCancel<'local>(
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
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_beginAddressScan<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        owned_lease_packet(&env, vault_address_scan_begin(), |handle| {
            vault_native_cancel_handle(handle)
        })
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_classifyAddressCandidate<'local>(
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
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_verifyVaultAddress<'local>(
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
                vault_custody_verify_address(handle.clone(), address.as_ptr(), address.len())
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

/// Status, then on success the display of the account QR with post-quantum keys.
/// The protected record stays in its direct buffer, as for signing.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_vaultPqAccountQr<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    authenticated: JByteBuffer<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match direct_payload(&env, &authenticated) {
            // SAFETY: The direct buffer remains readable through the call.
            Ok(payload) => unsafe { vault_custody_pq_account_qr(payload.as_ptr(), payload.len()) },
            Err(status) => VaultNativeFinishResult::failure(status),
        };
        buffer_packet(&env, result)
    }))
    .unwrap_or(ptr::null_mut())
}

fn display_packet(env: &JNIEnv<'_>, result: VaultNativeDisplayResult) -> jbyteArray {
    let result = NativeDisplayBuffer(result);
    let mut output = Zeroizing::new(Vec::new());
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

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_vaultExportBegin<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    kind: jint,
    intent: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = if kind < 0 {
            VaultNativeLeaseResult::failure(VaultNativeStatus::InvalidInput)
        } else {
            match fixed_bytes::<32>(&env, &intent) {
                // SAFETY: The fixed native intent remains live for this call.
                Ok(bytes) => unsafe {
                    vault_custody_export_begin(kind as u32, bytes.as_ptr(), bytes.len())
                },
                Err(status) => VaultNativeLeaseResult::failure(status),
            }
        };
        owned_lease_packet(&env, result, |lease| vault_custody_export_cancel(lease))
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_vaultExportFinish<'local>(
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
        accepted = Some(lease.clone());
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
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_vaultExportCancel<'local>(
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

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_vaultRenderAccount<'local>(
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
