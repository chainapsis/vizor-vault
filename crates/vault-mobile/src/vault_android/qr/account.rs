//! Export and render account QR frames over JNI.

use super::*;

struct NativeDisplayBuffer(VaultNativeDisplayResult);
impl Drop for NativeDisplayBuffer {
    fn drop(&mut self) {
        let buffer = std::mem::replace(&mut self.0.display, VaultMobileBuffer::empty());
        // SAFETY: The account display entry point allocated this buffer once.
        unsafe { vault_mobile_free(buffer) };
    }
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
