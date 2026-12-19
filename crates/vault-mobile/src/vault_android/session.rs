//! Map work tickets, lock events, privacy transitions and wallet context checks to JNI.

use super::*;

/// Returns the nonzero registry ticket, or 0 when refused.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_workBegin(
    _env: JNIEnv<'_>,
    _object: JObject<'_>,
    kind: jint,
) -> jlong {
    // The registry keeps tickets below 2^63.
    u32::try_from(kind).map_or(0, |kind| vault_work_begin(kind) as jlong)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_workPhase(
    _env: JNIEnv<'_>,
    _object: JObject<'_>,
    ticket: jlong,
    phase: jint,
) -> jint {
    vault_work_phase(
        u64::try_from(ticket).unwrap_or(0),
        u32::try_from(phase).unwrap_or(0),
    ) as jint
}

/// Zero is live; -1 preserves Rust's UINT32_MAX unknown-receipt sentinel.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_workRetirement(
    _env: JNIEnv<'_>,
    _object: JObject<'_>,
    ticket: jlong,
) -> jint {
    vault_work_retirement(u64::try_from(ticket).unwrap_or(0)) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_workEnd(
    _env: JNIEnv<'_>,
    _object: JObject<'_>,
    ticket: jlong,
) -> jint {
    vault_work_end(u64::try_from(ticket).unwrap_or(0)) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_workFault(
    _env: JNIEnv<'_>,
    _object: JObject<'_>,
    kind: jint,
) -> jint {
    vault_work_fault(u32::try_from(kind).unwrap_or(0)) as jint
}

/// An input outside u32 reads as unknown, which Rust refuses as storage.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_admission(
    _env: JNIEnv<'_>,
    _object: JObject<'_>,
    purpose: jint,
    facts: jint,
) -> jint {
    vault_admission(
        u32::try_from(purpose).unwrap_or(0),
        u32::try_from(facts).unwrap_or(0),
    ) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_workRetained(
    _env: JNIEnv<'_>,
    _object: JObject<'_>,
    ticket: jlong,
    facts: jint,
) -> jint {
    vault_work_retained(
        u64::try_from(ticket).unwrap_or(0),
        u32::try_from(facts).unwrap_or(u32::MAX),
    ) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_qrDisplay(
    _env: JNIEnv<'_>,
    _object: JObject<'_>,
    facts: jint,
) -> jint {
    vault_qr_display(u32::try_from(facts).unwrap_or(u32::MAX)) as jint
}

/// Latched fault bits; Kotlin treats any nonzero value as faulted.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_workFaults(
    _env: JNIEnv<'_>,
    _object: JObject<'_>,
) -> jint {
    vault_work_faults() as jint
}

pub(super) fn lifecycle_packet(env: &JNIEnv<'_>, result: &VaultLifecycleResult) -> jbyteArray {
    let mut payload = [0_u8; 28];
    payload[..4].copy_from_slice(&result.effects.to_be_bytes());
    payload[4..8].copy_from_slice(&result.reply.to_be_bytes());
    payload[8..12].copy_from_slice(&result.flags.to_be_bytes());
    payload[12..20].copy_from_slice(&result.ticket.to_be_bytes());
    payload[20..].copy_from_slice(&result.wake_ms.to_be_bytes());
    native_packet(env, result.status, &payload).unwrap_or_else(|_| {
        crate::viewing_api::lifecycle_delivery_failed();
        ptr::null_mut()
    })
}

/// Twenty big-endian bytes: ticket, phase, request code, outcome.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_permissionSnapshot<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let value = crate::vault_permission_snapshot(ticket as u64);
        let mut packet = [0u8; 20];
        packet[..8].copy_from_slice(&value.ticket.to_be_bytes());
        packet[8..12].copy_from_slice(&value.phase.to_be_bytes());
        packet[12..16].copy_from_slice(&value.request_code.to_be_bytes());
        packet[16..].copy_from_slice(&value.outcome.to_be_bytes());
        let Ok(output) = env.new_byte_array(20) else {
            return ptr::null_mut();
        };
        match env.set_byte_array_region(&output, 0, &packet.map(|byte| byte as i8)) {
            Ok(()) => output.into_raw(),
            Err(_) => ptr::null_mut(),
        }
    }))
    .unwrap_or(ptr::null_mut())
}

/// Packet: status, effects, reply, flags, ticket, wake milliseconds. A null
/// packet fails closed in Kotlin.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_lifecycleEvent<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    event: jint,
    now_ms: jlong,
    facts: jint,
    arg: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (
            u32::try_from(event),
            u64::try_from(now_ms),
            u32::try_from(facts),
        ) {
            // A negative delay is the unreadable sentinel; tickets stay opaque.
            (Ok(event), Ok(now_ms), Ok(facts)) => {
                vault_lifecycle_event(event, now_ms, facts, arg as u64)
            }
            _ => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_packet(&env, &result)
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_sessionTransition<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    event: jint,
    ticket: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        // Allocate before granting any id. A later copy failure releases only
        // an exact new permit that was never delivered to Kotlin.
        let output = match env.new_byte_array(40) {
            Ok(output) => output,
            Err(_) => return ptr::null_mut(),
        };
        let (event, ticket) = match (u32::try_from(event), u64::try_from(ticket)) {
            (Ok(event), Ok(ticket)) => (event, ticket),
            _ => (0, 0),
        };
        let value = vault_session_transition(event, ticket);
        let mut packet = [0_u8; 40];
        packet[..4].copy_from_slice(&(value.status as u32).to_be_bytes());
        packet[4..8].copy_from_slice(&value.flags.to_be_bytes());
        packet[8..16].copy_from_slice(&value.ticket.to_be_bytes());
        packet[16..24].copy_from_slice(&value.revision.to_be_bytes());
        packet[24..32].copy_from_slice(&value.generation.to_be_bytes());
        packet[32..].copy_from_slice(&value.wallet_epoch.to_be_bytes());
        match env.set_byte_array_region(&output, 0, &packet.map(|byte| byte as i8)) {
            Ok(()) => output.into_raw(),
            Err(_) => {
                crate::viewing_api::session_delivery_failed(event, &value);
                ptr::null_mut()
            }
        }
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_privacyTransition<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    event: jint,
    owner: jlong,
    facts: jint,
    cover: jlong,
    selection: jlong,
    state: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let output = match env.new_byte_array(40) {
            Ok(output) => output,
            Err(_) => return ptr::null_mut(),
        };
        let input = (
            u32::try_from(event),
            u64::try_from(owner),
            u32::try_from(facts),
            u64::try_from(cover),
            u64::try_from(selection),
            u32::try_from(state),
        );
        let value = match input {
            (Ok(event), Ok(owner), Ok(facts), Ok(cover), Ok(selection), Ok(state)) => {
                vault_privacy_transition(event, owner, facts, cover, selection, state)
            }
            _ => vault_privacy_transition(0, 0, 0, 0, 0, 0),
        };
        let mut packet = [0_u8; 40];
        packet[..4].copy_from_slice(&(value.status as u32).to_be_bytes());
        packet[4..8].copy_from_slice(&value.reply.to_be_bytes());
        packet[8..16].copy_from_slice(&value.owner.to_be_bytes());
        packet[16..24].copy_from_slice(&value.cover_epoch.to_be_bytes());
        packet[24..32].copy_from_slice(&value.selection_epoch.to_be_bytes());
        packet[32..36].copy_from_slice(&value.state.to_be_bytes());
        packet[36..].copy_from_slice(&value.flags.to_be_bytes());
        match env.set_byte_array_region(&output, 0, &packet.map(|byte| byte as i8)) {
            Ok(()) => output.into_raw(),
            Err(_) => {
                crate::viewing_api::privacy_delivery_failed(
                    u32::try_from(event).unwrap_or(0),
                    &value,
                );
                ptr::null_mut()
            }
        }
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_sessionSnapshot<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    native_fault: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(output) = env.new_byte_array(40) else {
            return ptr::null_mut();
        };
        let value = vault_session_snapshot(u32::try_from(native_fault).unwrap_or(2));
        let mut packet = [0_u8; 40];
        packet[..4].copy_from_slice(&(value.status as u32).to_be_bytes());
        packet[4..8].copy_from_slice(&value.selection.to_be_bytes());
        packet[8..12].copy_from_slice(&value.hidden.to_be_bytes());
        packet[12..16].copy_from_slice(&value.fault.to_be_bytes());
        packet[16..24].copy_from_slice(&value.revision.to_be_bytes());
        packet[24..32].copy_from_slice(&value.generation.to_be_bytes());
        packet[32..36].copy_from_slice(&value.kind.to_be_bytes());
        packet[36..].copy_from_slice(&value.flags.to_be_bytes());
        env.set_byte_array_region(&output, 0, &packet.map(|b| b as i8))
            .map_or(ptr::null_mut(), |()| output.into_raw())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_walletContextCheck<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    stage: jint,
    input: JByteBuffer<'local>,
    length: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        if !(1..=1024).contains(&length) {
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
        // Allocate before a successful reply may change its data-owner binding.
        let Ok(output) = env.new_byte_array(24) else {
            return ptr::null_mut();
        };
        // SAFETY: The direct buffer's native owner guarantees exact live,
        // immutable metadata bytes; no borrowed field escapes this call.
        let value = unsafe {
            vault_wallet_context_check(u32::try_from(stage).unwrap_or(0), address, capacity)
        };
        let mut packet = [0_u8; 24];
        packet[..4].copy_from_slice(&(value.status as u32).to_be_bytes());
        packet[4..8].copy_from_slice(&value.required.to_be_bytes());
        packet[8..12].copy_from_slice(&value.kind.to_be_bytes());
        packet[12..16].copy_from_slice(&value.reserved.to_be_bytes());
        packet[16..].copy_from_slice(&value.generation.to_be_bytes());
        env.set_byte_array_region(&output, 0, &packet.map(|b| b as i8))
            .map_or(ptr::null_mut(), |()| output.into_raw())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_storageInstall<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    area: jint,
    path: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        let (Ok(area), Ok(path)) = (u32::try_from(area), env.convert_byte_array(&path)) else {
            return VaultNativeStatus::InvalidInput as jint;
        };
        if path.is_empty() || path.len() > 4096 {
            return VaultNativeStatus::InvalidInput as jint;
        }
        // SAFETY: path is held live for this call; Android passes no protection
        // callbacks and Rust enforces private permissions directly.
        unsafe { vault_storage_install(area, path.as_ptr(), path.len(), ptr::null()) as jint }
    }))
    .unwrap_or(VaultNativeStatus::Internal as jint)
}

/// Packs status in the high 32 bits and the resulting setting value in the low
/// 32 bits; null/garbled JNI input cannot become success.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_policySetting(
    _env: JNIEnv<'_>,
    _object: JObject<'_>,
    setting: jint,
    op: jint,
    value: jint,
    facts: jint,
) -> jlong {
    catch_unwind(AssertUnwindSafe(|| {
        let (status, out) = match (
            u32::try_from(setting),
            u32::try_from(op),
            u32::try_from(value),
            u32::try_from(facts),
        ) {
            (Ok(setting), Ok(op), Ok(value), Ok(facts)) => {
                let mut out = 0;
                // SAFETY: out is a writable local for this call.
                let status = unsafe { vault_policy_setting(setting, op, value, facts, &mut out) };
                (status as u32, out)
            }
            _ => (VaultNativeStatus::InvalidInput as u32, 0),
        };
        (((u64::from(status)) << 32) | u64::from(out)) as jlong
    }))
    .unwrap_or(((VaultNativeStatus::Internal as u64) << 32) as jlong)
}

/// Twelve big-endian bytes: status, value, flags.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_policySettingLogged<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    setting: jint,
    op: jint,
    value: jint,
    facts: jint,
    local_day: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (
            u32::try_from(setting),
            u32::try_from(op),
            u32::try_from(value),
            u32::try_from(facts),
        ) {
            (Ok(setting), Ok(op), Ok(value), Ok(facts)) => {
                let day = u32::try_from(local_day).unwrap_or(u32::MAX);
                vault_policy_setting_logged(setting, op, value, facts, day)
            }
            _ => VaultPolicyResult {
                status: VaultNativeStatus::InvalidInput,
                value: 0,
                flags: 0,
            },
        };
        let mut packet = [0_u8; 12];
        packet[..4].copy_from_slice(&(result.status as u32).to_be_bytes());
        packet[4..8].copy_from_slice(&result.value.to_be_bytes());
        packet[8..12].copy_from_slice(&result.flags.to_be_bytes());
        let Ok(output) = env.new_byte_array(12) else {
            return ptr::null_mut();
        };
        env.set_byte_array_region(&output, 0, &packet.map(|byte| byte as i8))
            .map_or(ptr::null_mut(), |()| output.into_raw())
    }))
    .unwrap_or(ptr::null_mut())
}

fn security_packet(env: &JNIEnv<'_>, result: &VaultLifecycleResult) -> jbyteArray {
    let mut payload = [0_u8; 28];
    payload[..4].copy_from_slice(&result.effects.to_be_bytes());
    payload[4..8].copy_from_slice(&result.reply.to_be_bytes());
    payload[8..12].copy_from_slice(&result.flags.to_be_bytes());
    payload[12..20].copy_from_slice(&result.ticket.to_be_bytes());
    payload[20..].copy_from_slice(&result.wake_ms.to_be_bytes());
    native_packet(env, result.status, &payload).unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_securityEvent<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    event: jint,
    facts: jint,
    arg: jlong,
    local_day: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (
            u32::try_from(event),
            u32::try_from(facts),
            u64::try_from(arg),
        ) {
            (Ok(event), Ok(facts), Ok(arg)) => {
                let day = u32::try_from(local_day).unwrap_or(u32::MAX);
                vault_security_event(event, facts, arg, day)
            }
            _ => VaultLifecycleResult {
                status: VaultNativeStatus::InvalidInput,
                effects: 0,
                reply: 0,
                flags: 0,
                ticket: 0,
                wake_ms: 0,
            },
        };
        security_packet(&env, &result)
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_securitySignal<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    source: jint,
    session: JByteArray<'local>,
    local_day: jint,
    facts: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (
            u32::try_from(source),
            fixed_bytes::<8>(&env, &session),
            u32::try_from(facts),
        ) {
            (Ok(source), Ok(session), Ok(facts)) => {
                let day = u32::try_from(local_day).unwrap_or(u32::MAX);
                // SAFETY: `session` is an owned 8-byte buffer live for this call.
                unsafe {
                    vault_security_signal(source, session.as_ptr(), session.len(), day, facts)
                }
            }
            _ => VaultLifecycleResult {
                status: VaultNativeStatus::InvalidInput,
                effects: 0,
                reply: 0,
                flags: 0,
                ticket: 0,
                wake_ms: 0,
            },
        };
        security_packet(&env, &result)
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_securityLogFlush(
    _env: JNIEnv<'_>,
    _object: JObject<'_>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| vault_security_log_flush() as jint))
        .unwrap_or(VaultNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_securityLogRead<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    session: JByteArray<'local>,
    local_day: jint,
    facts: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (fixed_bytes::<8>(&env, &session), u32::try_from(facts)) {
            (Ok(session), Ok(facts)) => {
                let day = u32::try_from(local_day).unwrap_or(u32::MAX);
                // SAFETY: `session` is an owned 8-byte buffer live for this call.
                unsafe { vault_security_log_read(session.as_ptr(), session.len(), day, facts) }
            }
            _ => VaultNativeFinishResult {
                status: VaultNativeStatus::InvalidInput,
                response: VaultMobileBuffer::empty(),
            },
        };
        buffer_packet(&env, result)
    }))
    .unwrap_or(ptr::null_mut())
}
