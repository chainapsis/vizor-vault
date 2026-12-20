//! Direct JNI recovery access; no Flutter channel exposes these methods.

use super::*;
use crate::android::{fixed_bytes, native_packet, native_token};
use jni::{
    JNIEnv,
    objects::{JByteArray, JByteBuffer, JObject},
    sys::{jbyteArray, jint, jlong},
};
use vault_store::native_vault::PAYLOAD_BYTES;

mod authorized_read;
mod camera;
mod credential;
mod network;
mod owners;
mod protected;
mod qr;
mod session;
mod settings;
mod viewing;

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_walletCall<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    command: jint,
    input: JByteBuffer<'local>,
    length: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        if command < 0 || !(32..=4096).contains(&length) {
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
        // SAFETY: The direct native owner keeps this exact bounded buffer live and immutable.
        let result = unsafe { vault_wallet_call(command as u32, address.cast_const(), capacity) };
        buffer_packet(&env, result)
    }))
    .unwrap_or(ptr::null_mut())
}

fn owned_lease_packet(
    env: &JNIEnv<'_>,
    result: VaultNativeLeaseResult,
    cancel: impl FnOnce(VaultNativeToken) -> VaultNativeStatus,
) -> jbyteArray {
    let delivered = catch_unwind(AssertUnwindSafe(|| {
        native_packet(env, result.status, &result.lease.bytes)
    }))
    .unwrap_or(Err(VaultNativeStatus::Internal));
    if delivered.is_err() && result.status == VaultNativeStatus::Ok {
        let cleaned = catch_unwind(AssertUnwindSafe(|| cancel(result.lease)))
            .unwrap_or(VaultNativeStatus::Internal);
        if !matches!(
            cleaned,
            VaultNativeStatus::Ok
                | VaultNativeStatus::Expired
                | VaultNativeStatus::InvalidHandle
                | VaultNativeStatus::InvalidLease
        ) {
            return ptr::null_mut();
        }
    }
    delivered.unwrap_or(ptr::null_mut())
}

struct NativeBuffer(VaultNativeFinishResult);
impl Drop for NativeBuffer {
    fn drop(&mut self) {
        // SAFETY: The native entry point allocated this buffer exactly once.
        let buffer = std::mem::replace(&mut self.0.response, VaultMobileBuffer::empty());
        unsafe { vault_mobile_free(buffer) };
    }
}

fn direct_payload<'local>(
    env: &JNIEnv<'local>,
    buffer: &JByteBuffer<'local>,
) -> Result<&'local [u8], VaultNativeStatus> {
    let capacity = env
        .get_direct_buffer_capacity(buffer)
        .map_err(|_| VaultNativeStatus::InvalidInput)?;
    if capacity != PAYLOAD_BYTES {
        return Err(VaultNativeStatus::InvalidInput);
    }
    let address = env
        .get_direct_buffer_address(buffer)
        .map_err(|_| VaultNativeStatus::InvalidInput)?;
    if address.is_null() {
        return Err(VaultNativeStatus::InvalidInput);
    }
    // SAFETY: JNI keeps this direct buffer live, and the native input owner
    // keeps its bytes unchanged without concurrent mutation through this call.
    Ok(unsafe { std::slice::from_raw_parts(address.cast_const(), capacity) })
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_beginPhraseReveal<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = vault_phrase_reveal_begin();
        phrase_api::deliver_phrase_packet(
            result.status,
            &result.handle,
            &result.handle.bytes,
            |status, packet| native_packet(&env, status, packet),
            |handle| vault_native_cancel_handle(handle),
        )
        .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_revealVaultPhrase<'local>(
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
                vault_custody_reveal_phrase(
                    handle.clone(),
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
            &handle,
            words.as_slice(),
            |status, packet| native_packet(&env, status, packet),
            |handle| vault_native_cancel_handle(handle),
        )
        .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_cancelNativeHandle<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    handle: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &handle)
            .map(|handle| vault_native_cancel_handle(handle))
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(VaultNativeStatus::Internal) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_vaultValidate<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    payload: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        match fixed_bytes::<PAYLOAD_BYTES>(&env, &payload) {
            // SAFETY: The zeroizing array remains valid for the borrowed call.
            Ok(bytes) => unsafe { vault_custody_validate(bytes.as_ptr(), bytes.len()) },
            Err(status) => status,
        }
    }))
    .unwrap_or(VaultNativeStatus::Internal) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_vaultNetworkStatus<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    payload: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        match fixed_bytes::<PAYLOAD_BYTES>(&env, &payload) {
            // SAFETY: The zeroizing array remains valid for the borrowed call.
            Ok(bytes) => unsafe { vault_custody_network_status(bytes.as_ptr(), bytes.len()) },
            Err(status) => status,
        }
    }))
    .unwrap_or(VaultNativeStatus::Internal) as jint
}

fn buffer_packet(env: &JNIEnv<'_>, result: VaultNativeFinishResult) -> jbyteArray {
    let result = NativeBuffer(result);
    let bytes = if result.0.status == VaultNativeStatus::Ok {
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

fn lease_packet(env: &JNIEnv<'_>, result: VaultNativeLeaseResult) -> jbyteArray {
    native_packet(env, result.status, &result.lease.bytes).unwrap_or_else(|_| {
        if result.status == VaultNativeStatus::Ok {
            vault_custody_abort(result.lease);
        }
        ptr::null_mut()
    })
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_vaultDictionary<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        buffer_packet(&env, vault_custody_dictionary())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_vaultCreate<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        lease_packet(&env, vault_custody_create())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_vaultRestore<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    input: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| match fixed_bytes::<48>(&env, &input) {
        // SAFETY: The zeroizing array remains valid for the borrowed call.
        Ok(bytes) => lease_packet(&env, unsafe {
            vault_custody_restore(bytes.as_ptr(), bytes.len())
        }),
        Err(status) => native_packet(&env, status, &[]).unwrap_or(ptr::null_mut()),
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_vaultCompleteRestore<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
) -> jbyteArray {
    crate::ffi_guard(
        || token_buffer(&env, &token, |token| vault_custody_complete_restore(token)),
        std::ptr::null_mut,
    )
}

fn token_buffer(
    env: &JNIEnv<'_>,
    token: &JByteArray<'_>,
    action: impl FnOnce(VaultNativeToken) -> VaultNativeFinishResult,
) -> jbyteArray {
    let mut accepted = None;
    let result = catch_unwind(AssertUnwindSafe(|| {
        let token = native_token(env, token)?;
        accepted = Some(token.clone());
        Ok::<_, VaultNativeStatus>(buffer_packet(env, action(token)))
    }));
    match result {
        Ok(Ok(bytes)) if !bytes.is_null() => bytes,
        result => {
            if let Some(token) = accepted {
                vault_custody_abort(token);
            }
            let status = match result {
                Ok(Err(status)) => status,
                _ => VaultNativeStatus::Internal,
            };
            native_packet(env, status, &[]).unwrap_or(ptr::null_mut())
        }
    }
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_vaultWords<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
) -> jbyteArray {
    crate::ffi_guard(
        || token_buffer(&env, &token, |token| vault_custody_words(token)),
        std::ptr::null_mut,
    )
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_vaultQuizBegin<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
) -> jbyteArray {
    crate::ffi_guard(
        || token_buffer(&env, &token, |token| vault_custody_quiz_begin(token)),
        std::ptr::null_mut,
    )
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_vaultQuizChoose<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
    generation: jlong,
    option: jint,
) -> jbyteArray {
    crate::ffi_guard(
        || {
            let (Ok(generation), Ok(option)) = (u64::try_from(generation), u8::try_from(option))
            else {
                return native_packet(&env, VaultNativeStatus::InvalidInput, &[])
                    .unwrap_or(ptr::null_mut());
            };
            token_buffer(&env, &token, |token| {
                vault_custody_quiz_choose(token, generation, option)
            })
        },
        std::ptr::null_mut,
    )
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_vaultQuizResume<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
    generation: jlong,
) -> jbyteArray {
    crate::ffi_guard(
        || {
            let Ok(generation) = u64::try_from(generation) else {
                return native_packet(&env, VaultNativeStatus::InvalidInput, &[])
                    .unwrap_or(ptr::null_mut());
            };
            token_buffer(&env, &token, |token| {
                vault_custody_quiz_resume(token, generation)
            })
        },
        std::ptr::null_mut,
    )
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_vaultQuizReturn<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &token)
            .map(|token| vault_custody_quiz_return(token))
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(VaultNativeStatus::Internal) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_vaultCompleteCreation<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
) -> jbyteArray {
    crate::ffi_guard(
        || token_buffer(&env, &token, |token| vault_custody_complete_creation(token)),
        std::ptr::null_mut,
    )
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_vaultAbort<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &token)
            .map(|token| vault_custody_abort(token))
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(VaultNativeStatus::Internal) as jint
}

fn fixed_packet(env: &JNIEnv<'_>, bytes: &[u8]) -> jbyteArray {
    env.byte_array_from_slice(bytes)
        .map_or(ptr::null_mut(), |output| output.into_raw())
}
