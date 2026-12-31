//! Handle passphrase input and viewing identity installation over JNI.

use super::*;

fn direct_passphrase<'local>(
    env: &JNIEnv<'local>,
    buffer: &JByteBuffer<'local>,
    length: jint,
) -> Result<&'local [u8], VaultNativeStatus> {
    let length = usize::try_from(length).map_err(|_| VaultNativeStatus::InvalidInput)?;
    if length > vizor_vault_store::passphrase::MAX_RAW_PASSPHRASE_BYTES {
        return Err(VaultNativeStatus::ResourceLimit);
    }
    let capacity = env
        .get_direct_buffer_capacity(buffer)
        .map_err(|_| VaultNativeStatus::InvalidInput)?;
    if length > capacity {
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
    // SAFETY: The native input overlay owns the live direct allocation and keeps
    // it unchanged without concurrent mutation for this synchronous call. Only
    // its explicitly bounded prefix is borrowed. Kotlin wipes the whole
    // allocation after return, including rejected submissions.
    Ok(unsafe { std::slice::from_raw_parts(address.cast_const(), length) })
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_passphraseBegin<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    let mut accepted = None;
    let packet = catch_unwind(AssertUnwindSafe(|| {
        let result = vault_passphrase_context_begin();
        let context = if result.status == VaultNativeStatus::Ok {
            accepted.insert(result.context)
        } else {
            &result.context
        };
        native_packet(&env, result.status, &context.bytes).unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut());
    if packet.is_null()
        && let Some(context) = accepted
    {
        let _ = vault_passphrase_context_cancel(context);
    }
    packet
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_passphraseSubmit<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    context: JByteArray<'local>,
    first: JByteBuffer<'local>,
    first_length: jint,
    confirmation: JByteBuffer<'local>,
    confirmation_length: jint,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        let context = native_token(&env, &context)?;
        let first = direct_passphrase(&env, &first, first_length)?;
        let confirmation = direct_passphrase(&env, &confirmation, confirmation_length)?;
        // SAFETY: Both direct slices remain live until the native input overlay
        // wipes them after this call. Rust copies only into zeroizing owners.
        Ok::<_, VaultNativeStatus>(unsafe {
            vault_passphrase_context_submit(
                context,
                first.as_ptr(),
                first.len(),
                confirmation.as_ptr(),
                confirmation.len(),
            )
        })
    }))
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(|status| status) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_passphrasePrepare<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    context: JByteArray<'local>,
    payload: JByteBuffer<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        let context = native_token(&env, &context)?;
        let payload = direct_payload(&env, &payload)?;
        // SAFETY: This exact protected record is borrowed synchronously; its
        // native platform owner retires the buffer before context commit.
        Ok::<_, VaultNativeStatus>(unsafe {
            vault_custody_passphrase_context_prepare(context, payload.as_ptr(), payload.len())
        })
    }))
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(|status| status) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_passphraseCommit<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    context: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &context)
            .map(|token| vault_passphrase_context_commit(token))
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(VaultNativeStatus::Internal) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_passphraseCancel<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    context: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &context)
            .map(|token| vault_passphrase_context_cancel(token))
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(VaultNativeStatus::Internal) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_passphraseStatus<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = vault_passphrase_context_status();
        env.byte_array_from_slice(&result.android_packet())
            .map(|array| array.into_raw())
            .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_viewingInstallBegin<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = vault_viewing_install_begin();
        native_packet(&env, result.status, &result.install.bytes).unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_vaultViewingInstallPrepare<
    'local,
>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    install: JByteArray<'local>,
    payload: JByteBuffer<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        let install = match native_token(&env, &install) {
            Ok(install) => install,
            Err(status) => return status as jint,
        };
        match direct_payload(&env, &payload) {
            // SAFETY: The direct native buffer remains live through the call.
            Ok(payload) => unsafe {
                vault_custody_viewing_install_prepare(install, payload.as_ptr(), payload.len())
                    as jint
            },
            Err(status) => status as jint,
        }
    }))
    .unwrap_or(VaultNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_viewingInstallCommit<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    install: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &install)
            .map(|install| vault_viewing_install_commit(install))
            .unwrap_or_else(|status| status) as jint
    }))
    .unwrap_or(VaultNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_viewingInstallCancel<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    install: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &install)
            .map(|install| vault_viewing_install_cancel(install))
            .unwrap_or_else(|status| status) as jint
    }))
    .unwrap_or(VaultNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_viewingInvalidate(
    _env: JNIEnv<'_>,
    _object: JObject<'_>,
) -> jint {
    crate::ffi_guard(
        || vault_viewing_invalidate() as jint,
        || crate::VaultNativeStatus::Internal as jint,
    )
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_viewingStatus(
    _env: JNIEnv<'_>,
    _object: JObject<'_>,
) -> jint {
    crate::ffi_guard(
        || vault_viewing_status() as jint,
        || crate::VaultNativeStatus::Internal as jint,
    )
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_recoveryCheckVerify<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    indices: JByteBuffer<'local>,
    length: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match bounded_direct(
            &env,
            &indices,
            length,
            vizor_vault_store::native_vault::WORD_COUNT * 2,
        ) {
            // SAFETY: Kotlin owns this direct allocation and wipes it after this
            // synchronous call. Rust copies word indices into a zeroizing array.
            Ok(slice) => unsafe { vault_recovery_check_verify(slice.as_ptr(), slice.len()) },
            Err(status) => VaultRecoveryCheckResult {
                status,
                verdict: VAULT_RECOVERY_CHECK_VERDICT_NONE,
            },
        };
        native_packet(&env, result.status, &result.verdict.to_be_bytes()).unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}
