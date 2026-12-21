//! Switch the active network using opaque tokens and public namespace metadata.

use super::*;

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_networkState(
    env: JNIEnv<'_>,
    _object: JObject<'_>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let value = vault_network_state();
        native_packet(&env, value.status, &value.android_packet()[4..]).unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_networkBindCurrent(
    env: JNIEnv<'_>,
    _object: JObject<'_>,
    generation: JByteArray<'_>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        match fixed_bytes::<32>(&env, &generation) {
            Ok(bytes) => {
                (unsafe { vault_network_bind_current(bytes.as_ptr(), bytes.len()) }) as jint
            }
            Err(status) => status as jint,
        }
    }))
    .unwrap_or(VaultNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_networkAuthorizationBegin(
    env: JNIEnv<'_>,
    _object: JObject<'_>,
    generation: JByteArray<'_>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = fixed_bytes::<32>(&env, &generation).map(|bytes| {
            // SAFETY: The owned fixed-size binding remains readable for the call.
            unsafe { vault_network_authorization_begin(bytes.as_ptr(), bytes.len()) }
        });
        let (status, token) = match result {
            Ok(value) => (value.status, value.token),
            Err(status) => (status, VaultNativeToken { bytes: [0; 32] }),
        };
        native_packet(&env, status, &token.bytes).unwrap_or_else(|_| {
            if status == VaultNativeStatus::Ok {
                let _ = vault_network_switch_cancel(token);
            }
            ptr::null_mut()
        })
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_networkSwitchBegin(
    env: JNIEnv<'_>,
    _object: JObject<'_>,
    target: jint,
    generation: JByteArray<'_>,
    authorization: JByteArray<'_>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = (|| {
            if target < 0 {
                return Err(VaultNativeStatus::InvalidInput);
            }
            let bytes = fixed_bytes::<32>(&env, &generation)?;
            let mut authorization = match env.get_array_length(&authorization) {
                Ok(0) => None,
                Ok(32) => Some(fixed_bytes::<32>(&env, &authorization)?),
                _ => return Err(VaultNativeStatus::InvalidInput),
            };
            // SAFETY: These fixed-size owned regions remain valid for the call.
            let result = unsafe {
                vault_network_switch_begin(
                    target as u32,
                    bytes.as_ptr(),
                    bytes.len(),
                    authorization
                        .as_ref()
                        .map_or(ptr::null(), |value| value.as_ptr()),
                    authorization.as_ref().map_or(0, |value| value.len()),
                )
            };
            if let Some(value) = authorization.as_mut() {
                value.zeroize();
            }
            Ok(result)
        })();
        let result = result.unwrap_or_else(|status| VaultNetworkSwitchResult {
            status,
            token: VaultNativeToken::default(),
            requires_read: 0,
        });
        let bytes = result.android_packet();
        env.byte_array_from_slice(bytes.as_slice())
            .map(|array| array.into_raw())
            .unwrap_or_else(|_| {
                if result.status == VaultNativeStatus::Ok {
                    let _ = vault_network_switch_cancel(result.token);
                }
                ptr::null_mut()
            })
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_networkSwitchPrepare(
    env: JNIEnv<'_>,
    _object: JObject<'_>,
    token: JByteArray<'_>,
    payload: JByteArray<'_>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        let token = match native_token(&env, &token) {
            Ok(value) => value,
            Err(status) => return status as jint,
        };
        match fixed_bytes::<PAYLOAD_BYTES>(&env, &payload) {
            Ok(bytes) => {
                (unsafe { vault_network_switch_prepare(token, bytes.as_ptr(), bytes.len()) })
                    as jint
            }
            Err(status) => status as jint,
        }
    }))
    .unwrap_or(VaultNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_networkSwitchCommit(
    env: JNIEnv<'_>,
    _object: JObject<'_>,
    token: JByteArray<'_>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| match native_token(&env, &token) {
        Ok(value) => vault_network_switch_commit(value) as jint,
        Err(status) => status as jint,
    }))
    .unwrap_or(VaultNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_networkSwitchCancel(
    env: JNIEnv<'_>,
    _object: JObject<'_>,
    token: JByteArray<'_>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| match native_token(&env, &token) {
        Ok(value) => vault_network_switch_cancel(value) as jint,
        Err(status) => status as jint,
    }))
    .unwrap_or(VaultNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_networkWalletRemoved(
    _env: JNIEnv<'_>,
    _object: JObject<'_>,
) -> jint {
    crate::ffi_guard(
        || vault_network_wallet_removed() as jint,
        || crate::VaultNativeStatus::Internal as jint,
    )
}
