//! JNI relay for the Rust biometric settings, presentation write, appearance
//! ticket and retirement-result owners.
//!
//! No secret bytes enter a JNI heap copy: the one credential probe borrows a
//! bounded direct buffer wiped immediately by the caller. Tokens live only in
//! zeroizing locals while copied into a native-only Java array.

use super::*;

fn bounded_array(
    env: &JNIEnv<'_>,
    array: &JByteArray<'_>,
    limit: usize,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    let length = env
        .get_array_length(array)
        .map_err(|_| VaultNativeStatus::InvalidInput)?;
    if length < 0 || length as usize > limit {
        return Err(VaultNativeStatus::InvalidInput);
    }
    env.convert_byte_array(array)
        .map(Zeroizing::new)
        .map_err(|_| VaultNativeStatus::InvalidInput)
}

fn bounded_direct<'local>(
    env: &JNIEnv<'local>,
    buffer: &JByteBuffer<'local>,
    length: jint,
    limit: usize,
) -> Result<&'local [u8], VaultNativeStatus> {
    let length = usize::try_from(length).map_err(|_| VaultNativeStatus::InvalidInput)?;
    if length > limit {
        return Err(VaultNativeStatus::InvalidInput);
    }
    let capacity = env
        .get_direct_buffer_capacity(buffer)
        .map_err(|_| VaultNativeStatus::InvalidInput)?;
    if capacity < length {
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
    // SAFETY: Kotlin owns this direct allocation and wipes it after this
    // synchronous call. Rust copies only this bounded prefix into zeroizing
    // storage before returning.
    Ok(unsafe { std::slice::from_raw_parts(address.cast_const(), length) })
}

fn lifecycle(env: &JNIEnv<'_>, result: &VaultLifecycleResult) -> jbyteArray {
    session::lifecycle_packet(env, result)
}

fn invalid_lifecycle(env: &JNIEnv<'_>) -> jbyteArray {
    lifecycle(
        env,
        &VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
    )
}

fn raw_packet(env: &JNIEnv<'_>, packet: &[u8]) -> jbyteArray {
    let owned = Zeroizing::new(packet.to_vec());
    env.byte_array_from_slice(&owned)
        .map(|array| array.into_raw())
        .unwrap_or(ptr::null_mut())
}

fn work_packet(
    env: &JNIEnv<'_>,
    status: VaultNativeStatus,
    work: u32,
    revision: u32,
    reserved: u32,
    bytes: VaultMobileBuffer,
) -> jbyteArray {
    let slice = if bytes.data.is_null() || bytes.len == 0 {
        &[]
    } else {
        // SAFETY: Rust owns this buffer until `vault_mobile_free` below.
        unsafe { std::slice::from_raw_parts(bytes.data, bytes.len) }
    };
    let mut packet = Zeroizing::new(Vec::with_capacity(20 + slice.len()));
    packet.extend_from_slice(&(status as u32).to_be_bytes());
    packet.extend_from_slice(&work.to_be_bytes());
    packet.extend_from_slice(&revision.to_be_bytes());
    packet.extend_from_slice(&reserved.to_be_bytes());
    packet.extend_from_slice(&(slice.len() as u32).to_be_bytes());
    packet.extend_from_slice(slice);
    // SAFETY: Allocated once by the matching Rust `*_work` export.
    unsafe { vault_mobile_free(bytes) };
    raw_packet(env, &packet)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_settingsToken<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    let mut out = Zeroizing::new([0u8; 32]);
    let status = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: `out` is a live writable 32-byte local for this call.
        unsafe { crate::vault_settings_token(ticket as u64, out.as_mut_ptr()) }
    }))
    .unwrap_or(VaultNativeStatus::Internal);
    native_packet(&env, status, out.as_slice()).unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_settingsBegin<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    operation: jint,
    target: jint,
    session: JByteArray<'local>,
    now: jlong,
    facts: jint,
    clock: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Ok(session), Ok(clock)) = (
            bounded_array(&env, &session, 16),
            bounded_array(&env, &clock, 24),
        ) else {
            return invalid_lifecycle(&env);
        };
        let value = catch_unwind(AssertUnwindSafe(|| {
            // SAFETY: Bounded zeroizing locals live across this synchronous call.
            unsafe {
                crate::vault_settings_begin(
                    ticket as u64,
                    operation as u32,
                    target as u32,
                    session.as_ptr(),
                    session.len(),
                    now as u64,
                    facts as u32,
                    clock.as_ptr(),
                    clock.len(),
                )
            }
        }))
        .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal));
        lifecycle(&env, &value)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_settingsSubmit<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    token: JByteArray<'local>,
    now: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(token) = bounded_array(&env, &token, 32) else {
            return invalid_lifecycle(&env);
        };
        let value = catch_unwind(AssertUnwindSafe(|| {
            // SAFETY: Bounded zeroizing token lives across this synchronous call.
            unsafe {
                crate::vault_settings_submit(
                    ticket as u64,
                    token.as_ptr(),
                    token.len(),
                    now as u64,
                )
            }
        }))
        .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal));
        lifecycle(&env, &value)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_settingsProbe<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    credential: JByteBuffer<'local>,
    credential_length: jint,
    now: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(credential) = bounded_direct(&env, &credential, credential_length, 64) else {
            return invalid_lifecycle(&env);
        };
        let value = catch_unwind(AssertUnwindSafe(|| {
            // SAFETY: Direct slice stays live and immutable for this call;
            // caller wipes it immediately after return.
            unsafe {
                crate::vault_settings_probe(
                    ticket as u64,
                    credential.as_ptr(),
                    credential.len(),
                    now as u64,
                )
            }
        }))
        .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal));
        lifecycle(&env, &value)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_settingsWork<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let value = crate::vault_settings_work(ticket as u64);
        work_packet(
            &env,
            value.status,
            value.work,
            value.revision,
            value.reserved,
            value.bytes,
        )
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_settingsWorkDone<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    work: jint,
    status: jint,
    revision: jint,
    bytes: JByteArray<'local>,
    now: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(bytes) = bounded_array(&env, &bytes, 128) else {
            return invalid_lifecycle(&env);
        };
        let value = catch_unwind(AssertUnwindSafe(|| {
            // SAFETY: Bounded zeroizing slice lives across this synchronous call.
            unsafe {
                crate::vault_settings_work_done(
                    ticket as u64,
                    work as u32,
                    status as u32,
                    revision as u32,
                    bytes.as_ptr(),
                    bytes.len(),
                    now as u64,
                )
            }
        }))
        .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal));
        lifecycle(&env, &value)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_settingsBiometricDone<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    revision: jint,
    outcome: jint,
    now: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let value = crate::vault_settings_biometric_done(
            ticket as u64,
            revision as u32,
            outcome as u32,
            now as u64,
        );
        lifecycle(&env, &value)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_settingsStep<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    now: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let value = crate::vault_settings_step(ticket as u64, now as u64);
        lifecycle(&env, &value)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_settingsCancel<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    reason: jint,
    now: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let value = crate::vault_settings_cancel(ticket as u64, reason as u32, now as u64);
        lifecycle(&env, &value)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_settingsAckAction<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    revision: jint,
    now: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let value = crate::vault_settings_ack_action(ticket as u64, revision as u32, now as u64);
        lifecycle(&env, &value)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_settingsSnapshot<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let s = crate::vault_settings_snapshot(ticket as u64);
        let mut packet = [0u8; 40];
        packet[0..8].copy_from_slice(&s.ticket.to_be_bytes());
        packet[8..12].copy_from_slice(&s.operation.to_be_bytes());
        packet[12..16].copy_from_slice(&s.action.to_be_bytes());
        packet[16..20].copy_from_slice(&s.target.to_be_bytes());
        packet[20..24].copy_from_slice(&s.revision.to_be_bytes());
        packet[24..28].copy_from_slice(&s.outcome.to_be_bytes());
        packet[28..32].copy_from_slice(&s.flags.to_be_bytes());
        packet[32..40].copy_from_slice(&s.retry_delay_ms.to_be_bytes());
        raw_packet(&env, &packet)
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_settingsPrompt<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let p = crate::vault_settings_prompt(ticket as u64);
        let mut packet = [0u8; 24];
        packet[0..4].copy_from_slice(&p.method.to_be_bytes());
        packet[4..8].copy_from_slice(&p.feedback.to_be_bytes());
        packet[8..12].copy_from_slice(&p.reserved.to_be_bytes());
        packet[12..16].copy_from_slice(&p.reserved2.to_be_bytes());
        packet[16..24].copy_from_slice(&p.delay_ms.to_be_bytes());
        raw_packet(&env, &packet)
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_presentationWriteBegin<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    session: JByteArray<'local>,
    name: JByteArray<'local>,
    avatar: jint,
    now: jlong,
    facts: jint,
    clock: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Ok(session), Ok(name), Ok(clock)) = (
            bounded_array(&env, &session, 16),
            bounded_array(&env, &name, 128),
            bounded_array(&env, &clock, 24),
        ) else {
            return invalid_lifecycle(&env);
        };
        let value = catch_unwind(AssertUnwindSafe(|| {
            // SAFETY: Bounded zeroizing locals live across this synchronous call.
            unsafe {
                crate::vault_presentation_write_begin(
                    ticket as u64,
                    session.as_ptr(),
                    session.len(),
                    name.as_ptr(),
                    name.len(),
                    avatar as u32,
                    now as u64,
                    facts as u32,
                    clock.as_ptr(),
                    clock.len(),
                )
            }
        }))
        .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal));
        lifecycle(&env, &value)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_presentationWriteSnapshot<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let s = crate::vault_presentation_write_snapshot(ticket as u64);
        let mut packet = [0u8; 32];
        packet[0..8].copy_from_slice(&s.ticket.to_be_bytes());
        packet[8..12].copy_from_slice(&s.action.to_be_bytes());
        packet[12..16].copy_from_slice(&s.revision.to_be_bytes());
        packet[16..20].copy_from_slice(&s.outcome.to_be_bytes());
        packet[20..24].copy_from_slice(&s.flags.to_be_bytes());
        packet[24..32].copy_from_slice(&s.retry_delay_ms.to_be_bytes());
        raw_packet(&env, &packet)
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_presentationWriteWork<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let value = crate::vault_presentation_write_work(ticket as u64);
        work_packet(
            &env,
            value.status,
            value.work,
            value.revision,
            value.reserved,
            value.bytes,
        )
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_presentationWriteWorkDone<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    work: jint,
    status: jint,
    revision: jint,
    bytes: JByteArray<'local>,
    now: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(bytes) = bounded_array(&env, &bytes, 128) else {
            return invalid_lifecycle(&env);
        };
        let value = catch_unwind(AssertUnwindSafe(|| {
            // SAFETY: Bounded zeroizing slice lives across this synchronous call.
            unsafe {
                crate::vault_presentation_write_work_done(
                    ticket as u64,
                    work as u32,
                    status as u32,
                    revision as u32,
                    bytes.as_ptr(),
                    bytes.len(),
                    now as u64,
                )
            }
        }))
        .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal));
        lifecycle(&env, &value)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_presentationWriteStep<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    now: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let value = crate::vault_presentation_write_step(ticket as u64, now as u64);
        lifecycle(&env, &value)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_presentationWriteCancel<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    reason: jint,
    now: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let value =
            crate::vault_presentation_write_cancel(ticket as u64, reason as u32, now as u64);
        lifecycle(&env, &value)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_presentationWriteAckAction<
    'local,
>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    revision: jint,
    now: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let value =
            crate::vault_presentation_write_ack_action(ticket as u64, revision as u32, now as u64);
        lifecycle(&env, &value)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_appearanceBegin<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    now: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let value = crate::vault_appearance_begin(now as u64);
        let mut packet = [0u8; 20];
        packet[0..4].copy_from_slice(&(value.status as u32).to_be_bytes());
        packet[4..12].copy_from_slice(&value.ticket.to_be_bytes());
        packet[12..20].copy_from_slice(&value.deadline_ms.to_be_bytes());
        raw_packet(&env, &packet)
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_appearanceFinish<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    work_status: jint,
    theme: jint,
    now: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let value = crate::vault_appearance_finish(
            ticket as u64,
            work_status as u32,
            theme as u32,
            now as u64,
        );
        let mut packet = [0u8; 16];
        packet[0..4].copy_from_slice(&(value.status as u32).to_be_bytes());
        packet[4..8].copy_from_slice(&value.outcome.to_be_bytes());
        packet[8..12].copy_from_slice(&value.theme.to_be_bytes());
        packet[12..16].copy_from_slice(&value.apply.to_be_bytes());
        raw_packet(&env, &packet)
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_retirementResult<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    outcome: jint,
    target_current: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let value = crate::vault_retirement_result(outcome as u32, target_current as u32);
        let mut packet = [0u8; 12];
        packet[0..4].copy_from_slice(&(value.status as u32).to_be_bytes());
        packet[4..8].copy_from_slice(&value.outcome.to_be_bytes());
        packet[8..12].copy_from_slice(&value.reserved.to_be_bytes());
        raw_packet(&env, &packet)
    }))
    .unwrap_or(ptr::null_mut())
}
