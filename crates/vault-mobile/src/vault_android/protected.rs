//! Direct JNI relay for Rust protected-slot, network-switch, and reveal coordinators.

use super::session::lifecycle_packet;
use super::*;
use zeroize::Zeroizing;

const MAX_REVEAL_BYTES: usize = 96 * 1024;

fn u64_arg(value: jlong) -> Option<u64> {
    u64::try_from(value).ok()
}

fn u32_arg(value: jint) -> Option<u32> {
    u32::try_from(value).ok()
}

#[allow(clippy::too_many_arguments)]
fn snapshot_packet(
    env: &JNIEnv<'_>,
    ticket: u64,
    kind: u32,
    phase: u32,
    action: u32,
    revision: u32,
    outcome: u32,
    flags: u32,
    deadline_ms: u64,
    retry_delay_ms: u64,
) -> jbyteArray {
    let mut payload = [0_u8; 48];
    payload[0..8].copy_from_slice(&ticket.to_be_bytes());
    payload[8..12].copy_from_slice(&kind.to_be_bytes());
    payload[12..16].copy_from_slice(&phase.to_be_bytes());
    payload[16..20].copy_from_slice(&action.to_be_bytes());
    payload[20..24].copy_from_slice(&revision.to_be_bytes());
    payload[24..28].copy_from_slice(&outcome.to_be_bytes());
    payload[28..32].copy_from_slice(&flags.to_be_bytes());
    payload[32..40].copy_from_slice(&deadline_ms.to_be_bytes());
    payload[40..48].copy_from_slice(&retry_delay_ms.to_be_bytes());
    let Ok(output) = env.new_byte_array(48) else {
        return ptr::null_mut();
    };
    match env.set_byte_array_region(&output, 0, &payload.map(|b| b as i8)) {
        Ok(()) => output.into_raw(),
        Err(_) => ptr::null_mut(),
    }
}

fn protected_bytes(env: &JNIEnv<'_>, s: VaultProtectedSnapshot) -> jbyteArray {
    snapshot_packet(
        env,
        s.ticket,
        s.intent,
        s.phase,
        s.action,
        s.revision,
        s.outcome,
        s.flags,
        s.deadline_ms,
        s.retry_delay_ms,
    )
}

fn switch_bytes(env: &JNIEnv<'_>, s: VaultSwitchSnapshot) -> jbyteArray {
    snapshot_packet(
        env,
        s.ticket,
        s.target,
        s.phase,
        s.action,
        s.revision,
        s.outcome,
        s.flags,
        s.deadline_ms,
        s.retry_delay_ms,
    )
}

fn reveal_bytes(env: &JNIEnv<'_>, s: VaultRevealSnapshot) -> jbyteArray {
    snapshot_packet(
        env,
        s.ticket,
        s.intent,
        s.phase,
        s.action,
        s.revision,
        s.outcome,
        s.flags,
        s.deadline_ms,
        s.retry_delay_ms,
    )
}

// --- Protected single-slot owner ---

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_protectedBegin<'local>(
    env: JNIEnv<'local>,
    _o: JObject<'local>,
    ticket: jlong,
    intent: jint,
    now_ms: jlong,
    facts: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Some(t), Some(i), Some(n), Some(f)) = (
            u64_arg(ticket),
            u32_arg(intent),
            u64_arg(now_ms),
            u32_arg(facts),
        ) else {
            return ptr::null_mut();
        };
        lifecycle_packet(&env, &vault_protected_begin(t, i, n, f))
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_protectedSnapshot<'local>(
    env: JNIEnv<'local>,
    _o: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        protected_bytes(&env, vault_protected_snapshot(u64_arg(ticket).unwrap_or(0)))
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_protectedBeginWork<'local>(
    env: JNIEnv<'local>,
    _o: JObject<'local>,
    ticket: jlong,
    commit_sent: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Some(t), Some(c), Some(n)) = (u64_arg(ticket), u32_arg(commit_sent), u64_arg(now_ms))
        else {
            return ptr::null_mut();
        };
        lifecycle_packet(&env, &vault_protected_begin_work(t, c, n))
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_protectedWorkDone<'local>(
    env: JNIEnv<'local>,
    _o: JObject<'local>,
    ticket: jlong,
    result: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Some(t), Some(r), Some(n)) = (u64_arg(ticket), u32_arg(result), u64_arg(now_ms))
        else {
            return ptr::null_mut();
        };
        lifecycle_packet(&env, &vault_protected_work_done(t, r, n))
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_protectedCancel<'local>(
    env: JNIEnv<'local>,
    _o: JObject<'local>,
    ticket: jlong,
    reason: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Some(t), Some(r), Some(n)) = (u64_arg(ticket), u32_arg(reason), u64_arg(now_ms))
        else {
            return ptr::null_mut();
        };
        lifecycle_packet(&env, &vault_protected_cancel(t, r, n))
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_protectedAck<'local>(
    env: JNIEnv<'local>,
    _o: JObject<'local>,
    ticket: jlong,
    revision: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Some(t), Some(r), Some(n)) = (u64_arg(ticket), u32_arg(revision), u64_arg(now_ms))
        else {
            return ptr::null_mut();
        };
        lifecycle_packet(&env, &vault_protected_ack(t, r, n))
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_protectedIsSlotFree(
    _env: JNIEnv<'_>,
    _o: JObject<'_>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| vault_protected_is_slot_free() as jint)).unwrap_or(0)
}

// --- Protected network-switch coordinator ---

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_protectedSwitchBegin<'local>(
    env: JNIEnv<'local>,
    _o: JObject<'local>,
    ticket: jlong,
    target: jint,
    now_ms: jlong,
    facts: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Some(t), Some(tg), Some(n), Some(f)) = (
            u64_arg(ticket),
            u32_arg(target),
            u64_arg(now_ms),
            u32_arg(facts),
        ) else {
            return ptr::null_mut();
        };
        lifecycle_packet(&env, &vault_protected_switch_begin(t, tg, n, f))
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_protectedSwitchSnapshot<'local>(
    env: JNIEnv<'local>,
    _o: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        switch_bytes(
            &env,
            vault_protected_switch_snapshot(u64_arg(ticket).unwrap_or(0)),
        )
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_protectedSwitchStep<'local>(
    env: JNIEnv<'local>,
    _o: JObject<'local>,
    ticket: jlong,
    step: jint,
    status: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Some(t), Some(st), Some(su), Some(n)) = (
            u64_arg(ticket),
            u32_arg(step),
            u32_arg(status),
            u64_arg(now_ms),
        ) else {
            return ptr::null_mut();
        };
        lifecycle_packet(&env, &vault_protected_switch_step(t, st, su, n))
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_protectedSwitchCancel<'local>(
    env: JNIEnv<'local>,
    _o: JObject<'local>,
    ticket: jlong,
    reason: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Some(t), Some(r), Some(n)) = (u64_arg(ticket), u32_arg(reason), u64_arg(now_ms))
        else {
            return ptr::null_mut();
        };
        lifecycle_packet(&env, &vault_protected_switch_cancel(t, r, n))
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_protectedSwitchAck<'local>(
    env: JNIEnv<'local>,
    _o: JObject<'local>,
    ticket: jlong,
    revision: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Some(t), Some(r), Some(n)) = (u64_arg(ticket), u32_arg(revision), u64_arg(now_ms))
        else {
            return ptr::null_mut();
        };
        lifecycle_packet(&env, &vault_protected_switch_ack(t, r, n))
    }))
    .unwrap_or(ptr::null_mut())
}

// --- Protected account and receive-address reveal coordinator ---

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_protectedRevealBegin<'local>(
    env: JNIEnv<'local>,
    _o: JObject<'local>,
    ticket: jlong,
    intent: jint,
    now_ms: jlong,
    facts: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Some(t), Some(i), Some(n), Some(f)) = (
            u64_arg(ticket),
            u32_arg(intent),
            u64_arg(now_ms),
            u32_arg(facts),
        ) else {
            return ptr::null_mut();
        };
        lifecycle_packet(&env, &vault_protected_reveal_begin(t, i, n, f))
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_protectedRevealSnapshot<'local>(
    env: JNIEnv<'local>,
    _o: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        reveal_bytes(
            &env,
            vault_protected_reveal_snapshot(u64_arg(ticket).unwrap_or(0)),
        )
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_protectedRevealStep<'local>(
    env: JNIEnv<'local>,
    _o: JObject<'local>,
    ticket: jlong,
    step: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Some(t), Some(s), Some(n)) = (u64_arg(ticket), u32_arg(step), u64_arg(now_ms)) else {
            return ptr::null_mut();
        };
        lifecycle_packet(&env, &vault_protected_reveal_step(t, s, n))
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_protectedRevealStore<'local>(
    env: JNIEnv<'local>,
    _o: JObject<'local>,
    ticket: jlong,
    bytes: JByteArray<'local>,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Some(t), Some(n)) = (u64_arg(ticket), u64_arg(now_ms)) else {
            return ptr::null_mut();
        };
        let Ok(len) = env.get_array_length(&bytes) else {
            return ptr::null_mut();
        };
        let Ok(len) = usize::try_from(len) else {
            return ptr::null_mut();
        };
        if len > MAX_REVEAL_BYTES {
            let res = unsafe { vault_protected_reveal_store(t, ptr::null(), len, n) };
            return lifecycle_packet(&env, &res);
        }
        let mut owned = Zeroizing::new(vec![0_u8; len]);
        if len > 0 {
            let mut raw = Zeroizing::new(vec![0_i8; len]);
            if env.get_byte_array_region(&bytes, 0, &mut raw).is_err() {
                return ptr::null_mut();
            }
            for (dst, src) in owned.iter_mut().zip(raw.iter()) {
                *dst = *src as u8;
            }
        }
        // SAFETY: `owned` stays valid and immutable for the duration of the call.
        let res = unsafe { vault_protected_reveal_store(t, owned.as_ptr(), owned.len(), n) };
        lifecycle_packet(&env, &res)
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_protectedRevealRead<'local>(
    env: JNIEnv<'local>,
    _o: JObject<'local>,
    ticket: jlong,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Some(t), Some(n)) = (u64_arg(ticket), u64_arg(now_ms)) else {
            return ptr::null_mut();
        };
        let mut buffer = Zeroizing::new(vec![0_u8; MAX_REVEAL_BYTES]);
        let mut written = 0_usize;
        // SAFETY: `buffer` is writable for `MAX_REVEAL_BYTES` bytes and `written` is valid.
        let res = unsafe {
            vault_protected_reveal_read(t, buffer.as_mut_ptr(), buffer.len(), &mut written, n)
        };
        let count = written.min(buffer.len());
        let mut out = Zeroizing::new(vec![0_i8; 12 + count]);
        out[0..4].copy_from_slice(&((res.status as u32).to_be_bytes()).map(|b| b as i8));
        out[4..8].copy_from_slice(&(res.outcome.to_be_bytes()).map(|b| b as i8));
        out[8..12].copy_from_slice(&(res.revision.to_be_bytes()).map(|b| b as i8));
        for (dst, src) in out[12..].iter_mut().zip(buffer[..count].iter()) {
            *dst = *src as i8;
        }
        let Ok(array) = env.new_byte_array(out.len() as i32) else {
            return ptr::null_mut();
        };
        match env.set_byte_array_region(&array, 0, &out) {
            Ok(()) => array.into_raw(),
            Err(_) => ptr::null_mut(),
        }
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_protectedRevealCancel<'local>(
    env: JNIEnv<'local>,
    _o: JObject<'local>,
    ticket: jlong,
    reason: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Some(t), Some(r), Some(n)) = (u64_arg(ticket), u32_arg(reason), u64_arg(now_ms))
        else {
            return ptr::null_mut();
        };
        lifecycle_packet(&env, &vault_protected_reveal_cancel(t, r, n))
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_protectedRevealAck<'local>(
    env: JNIEnv<'local>,
    _o: JObject<'local>,
    ticket: jlong,
    revision: jint,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Some(t), Some(r), Some(n)) = (u64_arg(ticket), u32_arg(revision), u64_arg(now_ms))
        else {
            return ptr::null_mut();
        };
        lifecycle_packet(&env, &vault_protected_reveal_ack(t, r, n))
    }))
    .unwrap_or(ptr::null_mut())
}
