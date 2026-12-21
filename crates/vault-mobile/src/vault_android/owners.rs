//! JNI relays for the Rust setup, passphrase-account and addition owners, plus the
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

fn setup_snapshot_bytes(value: crate::VaultSetupSnapshot) -> [u8; 92] {
    value.android_packet()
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
        let value = match catch_unwind(AssertUnwindSafe(|| {
            crate::viewing_api::setup_flow::android_work(ticket as u64)
        })) {
            Ok(value) => value,
            Err(_) => {
                crate::viewing_api::setup_flow::android_panic_lock();
                crate::VaultSetupWork {
                    status: VaultNativeStatus::Internal,
                    work: 0,
                    revision: 0,
                    reserved: 0,
                    bytes: VaultMobileBuffer::empty(),
                }
            }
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
// Passphrase-account owner.
// ---------------------------------------------------------------------------

fn extra_snapshot_bytes(value: crate::VaultPassphraseAccountSnapshot) -> [u8; 56] {
    value.android_packet()
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_passphraseAccountSnapshot<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        snapshot_packet(
            &env,
            &extra_snapshot_bytes(crate::vault_passphrase_account_snapshot(ticket as u64)),
        )
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_passphraseAccountBegin<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    now_ms: jlong,
    facts: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (u64::try_from(now_ms), u32::try_from(facts)) {
            (Ok(now_ms), Ok(facts)) => {
                crate::vault_passphrase_account_begin(ticket as u64, now_ms, facts)
            }
            _ => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_passphraseAccountToken<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    let mut out = Zeroizing::new([0u8; 32]);
    let status = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: `out` is a live writable 32-byte local for this call.
        unsafe { crate::vault_passphrase_account_token(ticket as u64, out.as_mut_ptr()) }
    }))
    .unwrap_or(VaultNativeStatus::Internal);
    token_packet(&env, status, out.as_slice())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_passphraseAccountSubmit<'local>(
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
                crate::vault_passphrase_account_submit(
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
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_passphraseAccountSelectedPayload<
    'local,
>(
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
            crate::viewing_api::passphrase_account_selected_payload(ticket as u64, root.as_slice())
        }))
        .unwrap_or(Err(VaultNativeStatus::Internal))
        .map(|value| (VaultNativeStatus::Ok, value))
        .unwrap_or_else(|status| (status, Zeroizing::new(Vec::new())));
        token_packet(&env, status, payload.as_slice())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_passphraseAccountPrepare<'local>(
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
                crate::vault_passphrase_account_prepare(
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
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_passphraseAccountCommit<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    revision: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (u32::try_from(revision), u64::try_from(now_ms)) {
            (Ok(revision), Ok(now_ms)) => {
                crate::vault_passphrase_account_commit(ticket as u64, revision, now_ms)
            }
            _ => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_passphraseAccountFail<'local>(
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
                crate::vault_passphrase_account_fail(ticket as u64, revision, outcome, now_ms)
            }
            _ => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_passphraseAccountCancel<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match u64::try_from(now_ms) {
            Ok(now_ms) => crate::vault_passphrase_account_cancel(ticket as u64, now_ms),
            Err(_) => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_passphraseAccountClose<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match u64::try_from(now_ms) {
            Ok(now_ms) => crate::vault_passphrase_account_close(ticket as u64, now_ms),
            Err(_) => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_passphraseAccountAck<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    revision: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (u32::try_from(revision), u64::try_from(now_ms)) {
            (Ok(revision), Ok(now_ms)) => {
                crate::vault_passphrase_account_ack(ticket as u64, revision, now_ms)
            }
            _ => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_result(&env, &result)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_passphraseAccountEffectsDone<
    'local,
>(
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
                crate::vault_passphrase_account_effects_done(ticket as u64, revision, facts, now_ms)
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
    value.android_packet()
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

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_setupSave<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    revision: jint,
    work: jint,
    root: JByteArray<'local>,
    os: JByteArray<'local>,
) -> jbyteArray {
    use crate::viewing_api::setup_flow;
    catch_unwind(AssertUnwindSafe(|| {
        let _claim = setup_flow::AndroidSaveClaim(ticket as u64, revision as u32, work as u32);
        let root = bounded_array(&env, &root, 64).ok()?;
        let os = bounded_array(&env, &os, 24).ok()?;
        let reply =
            setup_flow::execute_save(ticket as u64, revision as u32, work as u32, &root, &os)?;
        Some(raw_packet(&env, &reply))
    }))
    .unwrap_or_else(|_| {
        setup_flow::android_panic_lock();
        None
    })
    .unwrap_or(ptr::null_mut())
}
