//! Direct JNI recovery access; no Flutter channel exposes these methods.

use super::*;
use crate::android::{fixed_bytes, native_packet, native_token};
use jni::{
    JNIEnv,
    objects::{JByteArray, JObject},
    sys::{jbyteArray, jint},
};
use seal_core::native_vault::PAYLOAD_BYTES;

struct NativeBuffer(SealNativeFinishResult);
impl Drop for NativeBuffer {
    fn drop(&mut self) {
        // SAFETY: The native entry point allocated this buffer exactly once.
        let buffer = std::mem::replace(&mut self.0.response, SealMobileBuffer::empty());
        unsafe { seal_mobile_free(buffer) };
    }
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
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultExport<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    payload: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        match fixed_bytes::<PAYLOAD_BYTES>(&env, &payload) {
            // SAFETY: The zeroizing array remains valid for the borrowed call.
            Ok(bytes) => buffer_packet(&env, unsafe {
                seal_vault_export(bytes.as_ptr(), bytes.len())
            }),
            Err(status) => native_packet(&env, status, &[]).unwrap_or(ptr::null_mut()),
        }
    }))
    .unwrap_or(ptr::null_mut())
}
