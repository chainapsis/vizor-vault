//! JNI relays for the Rust setup, extra-word and addition owners, plus the
//! minimal Rust credential child used by setup. No decision lives here: every
//! export returns the bounded public snapshot/result or forwards native bytes.

use super::session::lifecycle_packet;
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

fn direct_bytes<'local>(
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

fn raw_packet(env: &JNIEnv<'_>, packet: &[u8]) -> jbyteArray {
    let owned = Zeroizing::new(packet.to_vec());
    env.byte_array_from_slice(&owned)
        .map(|array| array.into_raw())
        .unwrap_or(ptr::null_mut())
}

fn invalid_lifecycle(env: &JNIEnv<'_>) -> jbyteArray {
    lifecycle_packet(
        env,
        &VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
    )
}

fn lifecycle_result(env: &JNIEnv<'_>, result: &VaultLifecycleResult) -> jbyteArray {
    lifecycle_packet(env, result)
}

fn work_packet(
    env: &JNIEnv<'_>,
    status: VaultNativeStatus,
    work: u32,
    revision: u32,
    reserved: u32,
    bytes: VaultMobileBuffer,
) -> jbyteArray {
    let valid = bytes.data.is_null() || bytes.len <= 128;
    let slice = if bytes.data.is_null() || bytes.len == 0 || !valid {
        &[]
    } else {
        // SAFETY: Rust owns this bounded buffer until `vault_mobile_free` below.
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
    if !valid {
        return ptr::null_mut();
    }
    raw_packet(env, &packet)
}

fn token_packet(env: &JNIEnv<'_>, status: VaultNativeStatus, token: &[u8]) -> jbyteArray {
    native_packet(env, status, token).unwrap_or(ptr::null_mut())
}

fn snapshot_packet(env: &JNIEnv<'_>, payload: &[u8]) -> jbyteArray {
    raw_packet(env, payload)
}

// ---------------------------------------------------------------------------
// Setup owner.
// ---------------------------------------------------------------------------

fn setup_snapshot_bytes(value: crate::VaultSetupSnapshot) -> [u8; 80] {
    let mut packet = [0u8; 80];
    packet[0..8].copy_from_slice(&value.ticket.to_be_bytes());
    packet[8..12].copy_from_slice(&value.phase.to_be_bytes());
    packet[12..16].copy_from_slice(&value.action.to_be_bytes());
    packet[16..20].copy_from_slice(&value.revision.to_be_bytes());
    packet[20..24].copy_from_slice(&value.outcome.to_be_bytes());
    packet[24..28].copy_from_slice(&value.mode.to_be_bytes());
    packet[28..32].copy_from_slice(&value.method.to_be_bytes());
    packet[32..36].copy_from_slice(&value.feedback.to_be_bytes());
    packet[36..40].copy_from_slice(&value.round.to_be_bytes());
    packet[40..44].copy_from_slice(&value.tries_left.to_be_bytes());
    packet[44..48].copy_from_slice(&value.quiz_end.to_be_bytes());
    packet[48..52].copy_from_slice(&value.cleanup.to_be_bytes());
    packet[52..56].copy_from_slice(&value.refusal.to_be_bytes());
    packet[56..60].copy_from_slice(&value.flags.to_be_bytes());
    packet[60..64].copy_from_slice(&value.saving_revision.to_be_bytes());
    packet[64..68].copy_from_slice(&value.reserved.to_be_bytes());
    // bytes 68..72 are struct padding in the C ABI.
    packet[72..80].copy_from_slice(&value.retry_delay_ms.to_be_bytes());
    packet
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_setupSnapshot<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        snapshot_packet(
            &env,
            &setup_snapshot_bytes(crate::vault_setup_snapshot(ticket as u64)),
        )
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_setupBegin<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    mode: jint,
    now_ms: jlong,
    facts: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (
            u32::try_from(mode),
            u64::try_from(now_ms),
            u32::try_from(facts),
        ) {
            (Ok(mode), Ok(now_ms), Ok(facts)) => {
                crate::vault_setup_begin(ticket as u64, mode, now_ms, facts)
            }
            _ => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_setupAction<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    action: jint,
    revision: jint,
    value: jlong,
    now_ms: jlong,
    facts: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (
            u32::try_from(action),
            u32::try_from(revision),
            u64::try_from(now_ms),
            u32::try_from(facts),
        ) {
            (Ok(action), Ok(revision), Ok(now_ms), Ok(facts)) => crate::vault_setup_action(
                ticket as u64,
                action,
                revision,
                value as u64,
                now_ms,
                facts,
            ),
            _ => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_setupAck<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    revision: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match u32::try_from(revision) {
            Ok(revision) => crate::vault_setup_ack(ticket as u64, revision),
            Err(_) => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_setupEffectsDone<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    facts: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (u32::try_from(facts), u64::try_from(now_ms)) {
            (Ok(facts), Ok(now_ms)) => {
                crate::vault_setup_effects_done(ticket as u64, facts, now_ms)
            }
            _ => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_setupToken<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    let mut out = Zeroizing::new([0u8; 32]);
    let status = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: `out` is a live writable 32-byte local for this call.
        unsafe { crate::vault_setup_token(ticket as u64, out.as_mut_ptr()) }
    }))
    .unwrap_or(VaultNativeStatus::Internal);
    token_packet(&env, status, out.as_slice())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_setupSubmit<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    token: JByteArray<'local>,
    indices: JByteBuffer<'local>,
    indices_len: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Ok(token), Ok(indices), Ok(now_ms)) = (
            bounded_array(&env, &token, 32),
            direct_bytes(&env, &indices, indices_len, 48),
            u64::try_from(now_ms),
        ) else {
            return invalid_lifecycle(&env);
        };
        let result = catch_unwind(AssertUnwindSafe(|| {
            // SAFETY: bounded zeroizing token and direct buffer live through the call.
            unsafe {
                crate::vault_setup_submit(
                    ticket as u64,
                    token.as_ptr(),
                    token.len(),
                    indices.as_ptr(),
                    indices.len(),
                    now_ms,
                )
            }
        }))
        .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal));
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_setupWork<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let value = match catch_unwind(AssertUnwindSafe(|| crate::vault_setup_work(ticket as u64)))
        {
            Ok(value) => value,
            Err(_) => crate::VaultSetupWork {
                status: VaultNativeStatus::Internal,
                work: 0,
                revision: 0,
                reserved: 0,
                bytes: VaultMobileBuffer::empty(),
            },
        };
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
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_setupWorkDone<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    work: jint,
    status: jint,
    revision: jint,
    bytes: JByteArray<'local>,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Ok(work), Ok(status), Ok(revision), Ok(bytes), Ok(now_ms)) = (
            u32::try_from(work),
            u32::try_from(status),
            u32::try_from(revision),
            bounded_array(&env, &bytes, 128),
            u64::try_from(now_ms),
        ) else {
            return invalid_lifecycle(&env);
        };
        let result = catch_unwind(AssertUnwindSafe(|| {
            // SAFETY: bytes is a symmetric zeroizing owner for this call.
            unsafe {
                crate::vault_setup_work_done(
                    ticket as u64,
                    work,
                    status,
                    revision,
                    bytes.as_ptr(),
                    bytes.len(),
                    now_ms,
                )
            }
        }))
        .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal));
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_setupErased<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    revision: jint,
    cause: jint,
    clean: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (
            u32::try_from(revision),
            u32::try_from(cause),
            u8::try_from(clean),
            u64::try_from(now_ms),
        ) {
            (Ok(revision), Ok(cause), Ok(clean), Ok(now_ms)) => {
                crate::vault_setup_erased(ticket as u64, revision, cause, clean, now_ms)
            }
            _ => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

// ---------------------------------------------------------------------------
// Extra-word owner.
// ---------------------------------------------------------------------------

fn extra_snapshot_bytes(value: crate::VaultExtraWordSnapshot) -> [u8; 56] {
    let mut packet = [0u8; 56];
    packet[0..8].copy_from_slice(&value.ticket.to_be_bytes());
    packet[8..12].copy_from_slice(&value.phase.to_be_bytes());
    packet[12..16].copy_from_slice(&value.action.to_be_bytes());
    packet[16..20].copy_from_slice(&value.revision.to_be_bytes());
    packet[20..24].copy_from_slice(&value.outcome.to_be_bytes());
    packet[24..28].copy_from_slice(&value.feedback.to_be_bytes());
    packet[28..32].copy_from_slice(&value.flags.to_be_bytes());
    packet[32..40].copy_from_slice(&value.close_ticket.to_be_bytes());
    packet[40..48].copy_from_slice(&value.reserved.to_be_bytes());
    packet[48..56].copy_from_slice(&value.retry_delay_ms.to_be_bytes());
    packet
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_extraWordSnapshot<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        snapshot_packet(
            &env,
            &extra_snapshot_bytes(crate::vault_extra_word_snapshot(ticket as u64)),
        )
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_extraWordBegin<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    now_ms: jlong,
    facts: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (u64::try_from(now_ms), u32::try_from(facts)) {
            (Ok(now_ms), Ok(facts)) => crate::vault_extra_word_begin(ticket as u64, now_ms, facts),
            _ => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_extraWordToken<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    let mut out = Zeroizing::new([0u8; 32]);
    let status = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: `out` is a live writable 32-byte local for this call.
        unsafe { crate::vault_extra_word_token(ticket as u64, out.as_mut_ptr()) }
    }))
    .unwrap_or(VaultNativeStatus::Internal);
    token_packet(&env, status, out.as_slice())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_extraWordSubmit<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    token: JByteArray<'local>,
    first: JByteBuffer<'local>,
    first_len: jint,
    confirmation: JByteBuffer<'local>,
    confirmation_len: jint,
    now_ms: jlong,
    facts: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Ok(token), Ok(first), Ok(confirmation), Ok(now_ms), Ok(facts)) = (
            bounded_array(&env, &token, 32),
            direct_bytes(&env, &first, first_len, 256),
            direct_bytes(&env, &confirmation, confirmation_len, 256),
            u64::try_from(now_ms),
            u32::try_from(facts),
        ) else {
            return invalid_lifecycle(&env);
        };
        let result = catch_unwind(AssertUnwindSafe(|| {
            // SAFETY: bounded token/direct buffers live through this call.
            unsafe {
                crate::vault_extra_word_submit(
                    ticket as u64,
                    token.as_ptr(),
                    token.len(),
                    first.as_ptr(),
                    first.len(),
                    confirmation.as_ptr(),
                    confirmation.len(),
                    now_ms,
                    facts,
                )
            }
        }))
        .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal));
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_extraWordSelectedPayload<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    root: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(root) = bounded_array(&env, &root, 64) else {
            return token_packet(&env, VaultNativeStatus::InvalidInput, &[]);
        };
        let (status, payload) = catch_unwind(AssertUnwindSafe(|| {
            crate::viewing_api::extra_word_selected_payload(ticket as u64, root.as_slice())
        }))
        .unwrap_or(Err(VaultNativeStatus::Internal))
        .map(|value| (VaultNativeStatus::Ok, value))
        .unwrap_or_else(|status| (status, Zeroizing::new(Vec::new())));
        token_packet(&env, status, payload.as_slice())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_extraWordPrepare<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    revision: jint,
    payload: JByteBuffer<'local>,
    payload_len: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Ok(revision), Ok(payload), Ok(now_ms)) = (
            u32::try_from(revision),
            direct_bytes(&env, &payload, payload_len, 80),
            u64::try_from(now_ms),
        ) else {
            return invalid_lifecycle(&env);
        };
        if payload.len() != 80 {
            return invalid_lifecycle(&env);
        }
        let result = catch_unwind(AssertUnwindSafe(|| {
            // SAFETY: exact 80-byte direct payload for this call.
            unsafe {
                crate::vault_extra_word_prepare(
                    ticket as u64,
                    revision,
                    payload.as_ptr(),
                    payload.len(),
                    now_ms,
                )
            }
        }))
        .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal));
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_extraWordCommit<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    revision: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (u32::try_from(revision), u64::try_from(now_ms)) {
            (Ok(revision), Ok(now_ms)) => {
                crate::vault_extra_word_commit(ticket as u64, revision, now_ms)
            }
            _ => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_extraWordFail<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    revision: jint,
    outcome: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (
            u32::try_from(revision),
            u32::try_from(outcome),
            u64::try_from(now_ms),
        ) {
            (Ok(revision), Ok(outcome), Ok(now_ms)) => {
                crate::vault_extra_word_fail(ticket as u64, revision, outcome, now_ms)
            }
            _ => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_extraWordCancel<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match u64::try_from(now_ms) {
            Ok(now_ms) => crate::vault_extra_word_cancel(ticket as u64, now_ms),
            Err(_) => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_extraWordClose<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match u64::try_from(now_ms) {
            Ok(now_ms) => crate::vault_extra_word_close(ticket as u64, now_ms),
            Err(_) => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_extraWordAck<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    revision: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (u32::try_from(revision), u64::try_from(now_ms)) {
            (Ok(revision), Ok(now_ms)) => {
                crate::vault_extra_word_ack(ticket as u64, revision, now_ms)
            }
            _ => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_extraWordEffectsDone<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    revision: jint,
    facts: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (
            u32::try_from(revision),
            u32::try_from(facts),
            u64::try_from(now_ms),
        ) {
            (Ok(revision), Ok(facts), Ok(now_ms)) => {
                crate::vault_extra_word_effects_done(ticket as u64, revision, facts, now_ms)
            }
            _ => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

// ---------------------------------------------------------------------------
// Addition owner.
// ---------------------------------------------------------------------------

fn addition_snapshot_bytes(value: crate::VaultAdditionSnapshot) -> [u8; 40] {
    let mut packet = [0u8; 40];
    packet[0..8].copy_from_slice(&value.ticket.to_be_bytes());
    packet[8..12].copy_from_slice(&value.phase.to_be_bytes());
    packet[12..16].copy_from_slice(&value.action.to_be_bytes());
    packet[16..20].copy_from_slice(&value.revision.to_be_bytes());
    packet[20..24].copy_from_slice(&value.outcome.to_be_bytes());
    packet[24..28].copy_from_slice(&value.flags.to_be_bytes());
    packet[28..32].copy_from_slice(&value.reserved.to_be_bytes());
    packet[32..40].copy_from_slice(&value.retry_delay_ms.to_be_bytes());
    packet
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_additionSnapshot<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        snapshot_packet(
            &env,
            &addition_snapshot_bytes(crate::vault_addition_snapshot(ticket as u64)),
        )
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_additionBegin<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    painted: jint,
    now_ms: jlong,
    facts: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (
            u32::try_from(painted),
            u64::try_from(now_ms),
            u32::try_from(facts),
        ) {
            (Ok(painted), Ok(now_ms), Ok(facts)) => {
                crate::vault_addition_begin(ticket as u64, painted, now_ms, facts)
            }
            _ => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_additionStep<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    revision: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (u32::try_from(revision), u64::try_from(now_ms)) {
            (Ok(revision), Ok(now_ms)) => {
                crate::vault_addition_step(ticket as u64, revision, now_ms)
            }
            _ => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_additionCancel<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match u64::try_from(now_ms) {
            Ok(now_ms) => crate::vault_addition_cancel(ticket as u64, now_ms),
            Err(_) => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_additionAck<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    revision: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (u32::try_from(revision), u64::try_from(now_ms)) {
            (Ok(revision), Ok(now_ms)) => {
                crate::vault_addition_ack(ticket as u64, revision, now_ms)
            }
            _ => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_additionEffectsDone<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    revision: jint,
    facts: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (
            u32::try_from(revision),
            u32::try_from(facts),
            u64::try_from(now_ms),
        ) {
            (Ok(revision), Ok(facts), Ok(now_ms)) => {
                crate::vault_addition_effects_done(ticket as u64, revision, facts, now_ms)
            }
            _ => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

// ---------------------------------------------------------------------------
// Rust credential child used by the setup parent.
// ---------------------------------------------------------------------------

fn credential_snapshot_bytes(value: crate::VaultCredentialSnapshot) -> [u8; 32] {
    let mut packet = [0u8; 32];
    packet[0..8].copy_from_slice(&value.ticket.to_be_bytes());
    packet[8..12].copy_from_slice(&value.action.to_be_bytes());
    packet[12..16].copy_from_slice(&value.revision.to_be_bytes());
    packet[16..20].copy_from_slice(&value.outcome.to_be_bytes());
    packet[20..24].copy_from_slice(&value.flags.to_be_bytes());
    packet[24..32].copy_from_slice(&value.retry_delay_ms.to_be_bytes());
    packet
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_credentialSnapshot<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        snapshot_packet(
            &env,
            &credential_snapshot_bytes(crate::vault_credential_snapshot(ticket as u64)),
        )
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_credentialPrompt<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let value = crate::vault_credential_prompt(ticket as u64);
        let mut packet = [0u8; 24];
        packet[0..4].copy_from_slice(&value.purpose.to_be_bytes());
        packet[4..8].copy_from_slice(&value.method.to_be_bytes());
        packet[8..12].copy_from_slice(&value.feedback.to_be_bytes());
        packet[12..16].copy_from_slice(&value.reserved.to_be_bytes());
        packet[16..24].copy_from_slice(&value.delay_ms.to_be_bytes());
        raw_packet(&env, &packet)
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_credentialToken<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    let mut out = Zeroizing::new([0u8; 32]);
    let status = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: `out` is a live writable 32-byte local for this call.
        unsafe { crate::vault_credential_token(ticket as u64, out.as_mut_ptr()) }
    }))
    .unwrap_or(VaultNativeStatus::Internal);
    token_packet(&env, status, out.as_slice())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_credentialBegin<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    kind: jint,
    purpose: jint,
    parent: jlong,
    method: jint,
    intent: JByteArray<'local>,
    session: JByteArray<'local>,
    now_ms: jlong,
    facts: jint,
    expected_policy: jint,
    clock: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Ok(intent), Ok(session), Ok(clock)) = (
            bounded_array(&env, &intent, 64),
            bounded_array(&env, &session, 16),
            bounded_array(&env, &clock, 24),
        ) else {
            return invalid_lifecycle(&env);
        };
        if clock.len() != 24 {
            return invalid_lifecycle(&env);
        }
        let (Ok(kind), Ok(purpose), Ok(method), Ok(now_ms), Ok(facts), Ok(expected)) = (
            u32::try_from(kind),
            u32::try_from(purpose),
            u32::try_from(method),
            u64::try_from(now_ms),
            u32::try_from(facts),
            u32::try_from(expected_policy),
        ) else {
            return invalid_lifecycle(&env);
        };
        let result = catch_unwind(AssertUnwindSafe(|| {
            // SAFETY: zeroizing bounded input owners live through this call.
            unsafe {
                crate::vault_credential_begin(
                    ticket as u64,
                    kind,
                    purpose,
                    parent as u64,
                    method,
                    intent.as_ptr(),
                    intent.len(),
                    session.as_ptr(),
                    session.len(),
                    now_ms,
                    facts,
                    expected,
                    clock.as_ptr(),
                    clock.len(),
                )
            }
        }))
        .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal));
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_credentialSubmit<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    token: JByteArray<'local>,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Ok(token), Ok(now_ms)) = (bounded_array(&env, &token, 32), u64::try_from(now_ms))
        else {
            return invalid_lifecycle(&env);
        };
        let result = catch_unwind(AssertUnwindSafe(|| {
            // SAFETY: zeroizing token owner lives through this call.
            unsafe {
                crate::vault_credential_submit(ticket as u64, token.as_ptr(), token.len(), now_ms)
            }
        }))
        .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal));
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_credentialProbe<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    credential: JByteBuffer<'local>,
    credential_len: jint,
    candidate: JByteBuffer<'local>,
    candidate_len: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Ok(credential), Ok(candidate), Ok(now_ms)) = (
            direct_bytes(&env, &credential, credential_len, 64),
            direct_bytes(&env, &candidate, candidate_len, 64),
            u64::try_from(now_ms),
        ) else {
            return invalid_lifecycle(&env);
        };
        let result = catch_unwind(AssertUnwindSafe(|| {
            // SAFETY: bounded direct slices live through this call and Kotlin wipes them after.
            unsafe {
                crate::vault_credential_probe(
                    ticket as u64,
                    credential.as_ptr(),
                    credential.len(),
                    candidate.as_ptr(),
                    candidate.len(),
                    now_ms,
                )
            }
        }))
        .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal));
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_credentialWork<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let value = match catch_unwind(AssertUnwindSafe(|| {
            crate::vault_credential_work(ticket as u64)
        })) {
            Ok(value) => value,
            Err(_) => crate::VaultCredentialWork {
                status: VaultNativeStatus::Internal,
                work: 0,
                revision: 0,
                reserved: 0,
                bytes: VaultMobileBuffer::empty(),
            },
        };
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
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_credentialWorkDone<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    work: jint,
    status: jint,
    revision: jint,
    bytes: JByteArray<'local>,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Ok(work), Ok(status), Ok(revision), Ok(bytes), Ok(now_ms)) = (
            u32::try_from(work),
            u32::try_from(status),
            u32::try_from(revision),
            bounded_array(&env, &bytes, 128),
            u64::try_from(now_ms),
        ) else {
            return invalid_lifecycle(&env);
        };
        let result = catch_unwind(AssertUnwindSafe(|| {
            // SAFETY: zeroizing bytes owner lives through this call.
            unsafe {
                crate::vault_credential_work_done(
                    ticket as u64,
                    work,
                    status,
                    revision,
                    bytes.as_ptr(),
                    bytes.len(),
                    now_ms,
                )
            }
        }))
        .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal));
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_credentialPromptDone<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    reason: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (u32::try_from(reason), u64::try_from(now_ms)) {
            (Ok(reason), Ok(now_ms)) => {
                crate::vault_credential_prompt_done(ticket as u64, reason, now_ms)
            }
            _ => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_credentialStep<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match u64::try_from(now_ms) {
            Ok(now_ms) => crate::vault_credential_step(ticket as u64, now_ms),
            Err(_) => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_credentialAckAction<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    revision: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (u32::try_from(revision), u64::try_from(now_ms)) {
            (Ok(revision), Ok(now_ms)) => {
                crate::vault_credential_ack_action(ticket as u64, revision, now_ms)
            }
            _ => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_credentialCancel<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    reason: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (u32::try_from(reason), u64::try_from(now_ms)) {
            (Ok(reason), Ok(now_ms)) => {
                crate::vault_credential_cancel(ticket as u64, reason, now_ms)
            }
            _ => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}
