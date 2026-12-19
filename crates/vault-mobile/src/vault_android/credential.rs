//! JNI relay for the Rust credential operation owner.
//!
//! No credential bytes enter a JNI heap copy: the one secret-bearing probe
//! borrows exact direct buffers. Tokens and returned grants live only in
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

fn token_packet(env: &JNIEnv<'_>, status: VaultNativeStatus, token: &[u8; 32]) -> jbyteArray {
    let mut payload = Zeroizing::new([0u8; 32]);
    payload.copy_from_slice(token);
    native_packet(env, status, payload.as_slice()).unwrap_or(ptr::null_mut())
}

/// Returns status plus one fresh 32-byte one-use challenge token.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_credentialToken<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    let mut out = Zeroizing::new([0u8; 32]);
    let status = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: out is a live writable 32-byte local for this call.
        unsafe { crate::vault_credential_token(ticket as u64, out.as_mut_ptr()) }
    }))
    .unwrap_or(VaultNativeStatus::Internal);
    token_packet(&env, status, &out)
}

/// Starts one credential flow on an already registered CREDENTIAL work ticket.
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
    now: jlong,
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
        let (Ok(kind), Ok(purpose), Ok(method), Ok(facts), Ok(expected_policy)) = (
            u32::try_from(kind),
            u32::try_from(purpose),
            u32::try_from(method),
            u32::try_from(facts),
            u32::try_from(expected_policy),
        ) else {
            return invalid_lifecycle(&env);
        };
        let value = catch_unwind(AssertUnwindSafe(|| {
            // SAFETY: the zeroizing owners live through the synchronous call and
            // Rust copies bounded inputs into its own zeroizing owners.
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
                    now as u64,
                    facts,
                    expected_policy,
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

/// Submits the one-use challenge token without credential bytes.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_credentialSubmit<'local>(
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
            // SAFETY: token is a live bounded zeroizing owner for this call.
            unsafe {
                crate::vault_credential_submit(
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

/// Borrows the credential and optional setup confirmation candidate exactly once.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_credentialProbe<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    credential: JByteBuffer<'local>,
    credential_length: jint,
    candidate: JByteBuffer<'local>,
    candidate_length: jint,
    now: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Ok(credential), Ok(candidate)) = (
            bounded_direct(&env, &credential, credential_length, 64),
            bounded_direct(&env, &candidate, candidate_length, 64),
        ) else {
            return invalid_lifecycle(&env);
        };
        let value = catch_unwind(AssertUnwindSafe(|| {
            // SAFETY: both direct slices remain live and immutable for this call;
            // Rust copies them into zeroizing owners and consumes them once.
            unsafe {
                crate::vault_credential_probe(
                    ticket as u64,
                    credential.as_ptr(),
                    credential.len(),
                    candidate.as_ptr(),
                    candidate.len(),
                    now as u64,
                )
            }
        }))
        .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal));
        lifecycle(&env, &value)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

/// Returns the bounded bytes needed by the current native work action.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_credentialWork<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let value = catch_unwind(AssertUnwindSafe(|| {
            crate::vault_credential_work(ticket as u64)
        }))
        .unwrap_or_else(|_| VaultCredentialWork {
            status: VaultNativeStatus::Internal,
            work: 0,
            revision: 0,
            reserved: 0,
            bytes: VaultMobileBuffer::empty(),
        });
        let len = if value.status == VaultNativeStatus::Ok {
            value.bytes.len
        } else {
            0
        };
        let bytes = if len > 0 && len <= 128 && !value.bytes.data.is_null() {
            // SAFETY: the guarded result owns this bounded allocation until freed below.
            unsafe { std::slice::from_raw_parts(value.bytes.data, len) }
        } else {
            &[]
        };
        let len_ok = len <= 128 && (len == 0 || !value.bytes.data.is_null());
        let packet = if len_ok {
            let mut packet = Zeroizing::new(Vec::with_capacity(20 + len));
            packet.extend_from_slice(&(value.status as u32).to_be_bytes());
            packet.extend_from_slice(&value.work.to_be_bytes());
            packet.extend_from_slice(&value.revision.to_be_bytes());
            packet.extend_from_slice(&value.reserved.to_be_bytes());
            packet.extend_from_slice(&(len as u32).to_be_bytes());
            packet.extend_from_slice(bytes);
            Some(raw_packet(&env, &packet))
        } else {
            None
        };
        // SAFETY: the native entry point allocated this buffer exactly once and
        // no borrow survives the copy above.
        unsafe { crate::vault_mobile_free(value.bytes) };
        packet.unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

/// Reports the exact work action result with bounded bytes.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_credentialWorkDone<'local>(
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
        let (Ok(work), Ok(status), Ok(revision)) = (
            u32::try_from(work),
            u32::try_from(status),
            u32::try_from(revision),
        ) else {
            return invalid_lifecycle(&env);
        };
        let Ok(bytes) = bounded_array(&env, &bytes, 128) else {
            return invalid_lifecycle(&env);
        };
        let value = catch_unwind(AssertUnwindSafe(|| {
            // SAFETY: bytes is a live bounded zeroizing owner through this call.
            unsafe {
                crate::vault_credential_work_done(
                    ticket as u64,
                    work,
                    status,
                    revision,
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
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_credentialPromptDone<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    reason: jint,
    now: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(reason) = u32::try_from(reason) else {
            return invalid_lifecycle(&env);
        };
        let value = crate::vault_credential_prompt_done(ticket as u64, reason, now as u64);
        lifecycle(&env, &value)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_credentialBiometricDone<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    revision: jint,
    outcome: jint,
    now: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Ok(revision), Ok(outcome)) = (u32::try_from(revision), u32::try_from(outcome)) else {
            return invalid_lifecycle(&env);
        };
        let value =
            crate::vault_credential_biometric_done(ticket as u64, revision, outcome, now as u64);
        lifecycle(&env, &value)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_credentialStep<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    now: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let value = crate::vault_credential_step(ticket as u64, now as u64);
        lifecycle(&env, &value)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_credentialAckAction<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    revision: jint,
    now: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(revision) = u32::try_from(revision) else {
            return invalid_lifecycle(&env);
        };
        let value = crate::vault_credential_ack_action(ticket as u64, revision, now as u64);
        lifecycle(&env, &value)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_credentialCancel<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    reason: jint,
    now: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(reason) = u32::try_from(reason) else {
            return invalid_lifecycle(&env);
        };
        let value = crate::vault_credential_cancel(ticket as u64, reason, now as u64);
        lifecycle(&env, &value)
    }))
    .unwrap_or_else(|_| invalid_lifecycle(&env))
}

/// Takes the completed flow's one-use grant; status plus 32 grant bytes.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_credentialTakeGrant<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    now: jlong,
) -> jbyteArray {
    let mut out = Zeroizing::new([0u8; 32]);
    let status = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: out is a live writable 32-byte local for this call.
        unsafe { crate::vault_credential_take_grant(ticket as u64, out.as_mut_ptr(), now as u64) }
    }))
    .unwrap_or(VaultNativeStatus::Internal);
    let mut payload = Zeroizing::new([0u8; 36]);
    payload[..4].copy_from_slice(&(status as u32).to_be_bytes());
    payload[4..].copy_from_slice(out.as_slice());
    match env.byte_array_from_slice(payload.as_slice()) {
        Ok(array) => array.into_raw(),
        Err(_) => {
            if status == VaultNativeStatus::Ok {
                // The caller never received the grant, so release it after the
                // Viewing lock has already been dropped by take_grant.
                let _ = crate::wallet_api::steps::cancel(out.as_slice());
            }
            ptr::null_mut()
        }
    }
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_credentialSnapshot<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let value = catch_unwind(AssertUnwindSafe(|| {
            crate::vault_credential_snapshot(ticket as u64)
        }))
        .unwrap_or_default();
        let mut packet = Zeroizing::new([0u8; 32]);
        packet[..8].copy_from_slice(&value.ticket.to_be_bytes());
        packet[8..12].copy_from_slice(&value.action.to_be_bytes());
        packet[12..16].copy_from_slice(&value.revision.to_be_bytes());
        packet[16..20].copy_from_slice(&value.outcome.to_be_bytes());
        packet[20..24].copy_from_slice(&value.flags.to_be_bytes());
        packet[24..32].copy_from_slice(&value.retry_delay_ms.to_be_bytes());
        raw_packet(&env, packet.as_slice())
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
        let value = catch_unwind(AssertUnwindSafe(|| {
            crate::vault_credential_prompt(ticket as u64)
        }))
        .unwrap_or_default();
        let mut packet = Zeroizing::new([0u8; 24]);
        packet[..4].copy_from_slice(&value.purpose.to_be_bytes());
        packet[4..8].copy_from_slice(&value.method.to_be_bytes());
        packet[8..12].copy_from_slice(&value.feedback.to_be_bytes());
        packet[12..16].copy_from_slice(&value.reserved.to_be_bytes());
        packet[16..].copy_from_slice(&value.delay_ms.to_be_bytes());
        raw_packet(&env, packet.as_slice())
    }))
    .unwrap_or(ptr::null_mut())
}
