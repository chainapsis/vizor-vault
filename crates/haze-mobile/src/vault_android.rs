//! Direct JNI recovery access; no Flutter channel exposes these methods.

use super::*;
use crate::android::{fixed_bytes, native_packet, native_token};
use haze_core::native_vault::PAYLOAD_BYTES;
use jni::{
    JNIEnv,
    objects::{JByteArray, JObject},
    sys::{jbyteArray, jint},
};
use std::{
    ffi::CString,
    fs::File,
    os::fd::{AsRawFd, FromRawFd},
    os::unix::fs::MetadataExt,
};

static REMOVAL_FILES: crate::vault_files::VaultFileOwners =
    crate::vault_files::VaultFileOwners::new();

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_beginVaultRemovalFiles<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    directory: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let opened = (|| {
            let length = env
                .get_array_length(&directory)
                .map_err(|_| HazeNativeStatus::InvalidInput)?;
            if !(1..=4096).contains(&length) {
                return Err(HazeNativeStatus::InvalidInput);
            }
            let bytes = env
                .convert_byte_array(&directory)
                .map_err(|_| HazeNativeStatus::InvalidInput)?;
            let path = CString::new(bytes).map_err(|_| HazeNativeStatus::InvalidInput)?;
            REMOVAL_FILES.begin(path)
        })();
        let (status, token) = match opened {
            Ok(token) => (HazeNativeStatus::Ok, token),
            Err(status) => (status, [0; 32]),
        };
        match native_packet(&env, status, &token) {
            Ok(packet) => packet,
            Err(_) => {
                if status == HazeNativeStatus::Ok {
                    let _ = REMOVAL_FILES.close(&token);
                }
                ptr::null_mut()
            }
        }
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_stepVaultRemovalFiles<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
    stage: jint,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        let token = match native_token(&env, &token) {
            Ok(token) => token,
            Err(status) => return status as jint,
        };
        if stage < 0 {
            return HazeNativeStatus::InvalidInput as jint;
        }
        REMOVAL_FILES.step(&token.bytes, stage as u32) as jint
    }))
    .unwrap_or(HazeNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_closeVaultRemovalFiles<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| match native_token(&env, &token) {
        Ok(token) => REMOVAL_FILES.close(&token.bytes) as jint,
        Err(status) => status as jint,
    }))
    .unwrap_or(HazeNativeStatus::Internal as jint)
}

struct NativeBuffer(HazeNativeFinishResult);
impl Drop for NativeBuffer {
    fn drop(&mut self) {
        // SAFETY: The native entry point allocated this buffer exactly once.
        let buffer = std::mem::replace(&mut self.0.response, HazeMobileBuffer::empty());
        unsafe { haze_mobile_free(buffer) };
    }
}

fn address_bytes(
    env: &JNIEnv<'_>,
    array: &JByteArray<'_>,
) -> Result<Zeroizing<Vec<u8>>, HazeNativeStatus> {
    let count = env
        .get_array_length(array)
        .map_err(|_| HazeNativeStatus::InvalidInput)? as usize;
    if !(1..=haze_core::MAX_RECEIVE_ADDRESS_BYTES).contains(&count) {
        return Err(HazeNativeStatus::InvalidInput);
    }
    env.convert_byte_array(array)
        .map(Zeroizing::new)
        .map_err(|_| HazeNativeStatus::InvalidInput)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_beginPhraseReveal<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = haze_phrase_reveal_begin();
        phrase_api::deliver_phrase_packet(
            result.status,
            result.handle,
            &result.handle.bytes,
            |status, packet| native_packet(&env, status, packet),
            |handle| haze_native_cancel_handle(handle),
        )
        .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_revealVaultPhrase<'local>(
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
                haze_vault_reveal_phrase(
                    handle,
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
            handle,
            words.as_slice(),
            |status, packet| native_packet(&env, status, packet),
            |handle| haze_native_cancel_handle(handle),
        )
        .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_beginAddressScan<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        vault_api::deliver_scan_handle(
            haze_address_scan_begin(),
            |status, handle| native_packet(&env, status, handle),
            |handle| haze_native_cancel_handle(handle),
        )
        .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_validateAddressCandidate<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    address: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        match address_bytes(&env, &address) {
            // SAFETY: Bounded zeroizing address storage outlives the native call.
            Ok(bytes) => unsafe { haze_address_validate_candidate(bytes.as_ptr(), bytes.len()) },
            Err(status) => status,
        }
    }))
    .unwrap_or(HazeNativeStatus::Internal) as jint
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_verifyVaultAddress<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    handle: JByteArray<'local>,
    payload: JByteArray<'local>,
    address: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(handle) = native_token(&env, &handle) else {
            return ptr::null_mut();
        };
        let result = match (
            fixed_bytes::<PAYLOAD_BYTES>(&env, &payload),
            address_bytes(&env, &address),
        ) {
            // SAFETY: Both owned zeroizing inputs remain immutable through return.
            (Ok(payload), Ok(address)) => unsafe {
                haze_vault_verify_address(
                    handle,
                    payload.as_ptr(),
                    payload.len(),
                    address.as_ptr(),
                    address.len(),
                )
            },
            (Err(status), _) | (_, Err(status)) => {
                address_api::HazeAddressVerificationResult::failure(status)
            }
        };
        address_api::deliver_address_result(
            result,
            handle,
            |status, packet| native_packet(&env, status, packet),
            |handle| haze_native_cancel_handle(handle),
        )
        .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultBeginReviewScan<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    payload: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match fixed_bytes::<PAYLOAD_BYTES>(&env, &payload) {
            // SAFETY: The owned zeroizing payload outlives this borrowed call.
            Ok(bytes) => unsafe { haze_vault_begin_review_scan(bytes.as_ptr(), bytes.len()) },
            Err(status) => HazeVaultScanResult {
                status,
                handle: HazeNativeToken {
                    bytes: [0; HANDLE_BYTES],
                },
            },
        };
        vault_api::deliver_scan_handle(
            result,
            |status, handle| native_packet(&env, status, handle),
            |handle| haze_native_cancel_handle(handle),
        )
        .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultBeginMultipleRecipientReviewScan<
    'local,
>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    payload: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match fixed_bytes::<PAYLOAD_BYTES>(&env, &payload) {
            // SAFETY: The owned zeroizing payload outlives this borrowed call.
            Ok(bytes) => unsafe {
                haze_vault_begin_multiple_recipient_review_scan(bytes.as_ptr(), bytes.len())
            },
            Err(status) => HazeVaultScanResult {
                status,
                handle: HazeNativeToken {
                    bytes: [0; HANDLE_BYTES],
                },
            },
        };
        vault_api::deliver_scan_handle(
            result,
            |status, handle| native_packet(&env, status, handle),
            |handle| haze_native_cancel_handle(handle),
        )
        .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultBeginMixedPoolReviewScan<
    'local,
>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    payload: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match fixed_bytes::<PAYLOAD_BYTES>(&env, &payload) {
            // SAFETY: The owned zeroizing payload outlives this borrowed call.
            Ok(bytes) => unsafe {
                haze_vault_begin_mixed_pool_review_scan(bytes.as_ptr(), bytes.len())
            },
            Err(status) => HazeVaultScanResult {
                status,
                handle: HazeNativeToken {
                    bytes: [0; HANDLE_BYTES],
                },
            },
        };
        vault_api::deliver_scan_handle(
            result,
            |status, handle| native_packet(&env, status, handle),
            |handle| haze_native_cancel_handle(handle),
        )
        .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultBeginLinkedTexReviewScan<
    'local,
>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    payload: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match fixed_bytes::<PAYLOAD_BYTES>(&env, &payload) {
            // SAFETY: The owned zeroizing payload outlives this borrowed call.
            Ok(bytes) => unsafe {
                haze_vault_begin_linked_tex_review_scan(bytes.as_ptr(), bytes.len())
            },
            Err(status) => HazeVaultScanResult {
                status,
                handle: HazeNativeToken {
                    bytes: [0; HANDLE_BYTES],
                },
            },
        };
        vault_api::deliver_scan_handle(
            result,
            |status, handle| native_packet(&env, status, handle),
            |handle| haze_native_cancel_handle(handle),
        )
        .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultBeginIndependentBatchReviewScan<
    'local,
>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    payload: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match fixed_bytes::<PAYLOAD_BYTES>(&env, &payload) {
            // SAFETY: The owned zeroizing payload outlives this borrowed call.
            Ok(bytes) => unsafe {
                haze_vault_begin_independent_batch_review_scan(bytes.as_ptr(), bytes.len())
            },
            Err(status) => HazeVaultScanResult {
                status,
                handle: HazeNativeToken {
                    bytes: [0; HANDLE_BYTES],
                },
            },
        };
        vault_api::deliver_scan_handle(
            result,
            |status, handle| native_packet(&env, status, handle),
            |handle| haze_native_cancel_handle(handle),
        )
        .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_cancelNativeHandle<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    handle: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        native_token(&env, &handle)
            .map(|handle| haze_native_cancel_handle(handle))
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(HazeNativeStatus::Internal) as jint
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
            Ok(bytes) => unsafe { haze_vault_validate(bytes.as_ptr(), bytes.len()) },
            Err(status) => status,
        }
    }))
    .unwrap_or(HazeNativeStatus::Internal) as jint
}

fn buffer_packet(env: &JNIEnv<'_>, result: HazeNativeFinishResult) -> jbyteArray {
    let result = NativeBuffer(result);
    let bytes = if result.0.status == HazeNativeStatus::Ok {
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

fn lease_packet(env: &JNIEnv<'_>, result: HazeNativeLeaseResult) -> jbyteArray {
    native_packet(env, result.status, &result.lease.bytes).unwrap_or_else(|_| {
        if result.status == HazeNativeStatus::Ok {
            haze_vault_abort(result.lease);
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
        buffer_packet(&env, haze_vault_dictionary())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultCreate<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| lease_packet(&env, haze_vault_create())))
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
            haze_vault_restore(bytes.as_ptr(), bytes.len())
        }),
        Err(status) => native_packet(&env, status, &[]).unwrap_or(ptr::null_mut()),
    }))
    .unwrap_or(ptr::null_mut())
}

fn token_buffer(
    env: &JNIEnv<'_>,
    token: &JByteArray<'_>,
    action: impl FnOnce(HazeNativeToken) -> HazeNativeFinishResult,
) -> jbyteArray {
    let mut accepted = None;
    let result = catch_unwind(AssertUnwindSafe(|| {
        let token = native_token(env, token)?;
        accepted = Some(token);
        Ok::<_, HazeNativeStatus>(buffer_packet(env, action(token)))
    }));
    match result {
        Ok(Ok(bytes)) if !bytes.is_null() => bytes,
        result => {
            if let Some(token) = accepted {
                haze_vault_abort(token);
            }
            let status = match result {
                Ok(Err(status)) => status,
                _ => HazeNativeStatus::Internal,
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
    token_buffer(&env, &token, |token| haze_vault_words(token))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultChallenge<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
) -> jbyteArray {
    token_buffer(&env, &token, |token| haze_vault_challenge(token))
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
            Ok(bytes) => unsafe { haze_vault_confirm(token, bytes.as_ptr(), bytes.len()) },
            Err(status) => {
                haze_vault_abort(token);
                HazeNativeFinishResult::failure(status)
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
            .map(|token| haze_vault_abort(token))
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(HazeNativeStatus::Internal) as jint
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
                haze_vault_export(bytes.as_ptr(), bytes.len())
            }),
            Err(status) => native_packet(&env, status, &[]).unwrap_or(ptr::null_mut()),
        }
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_vaultExportTexExtension<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    payload: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        match fixed_bytes::<PAYLOAD_BYTES>(&env, &payload) {
            // SAFETY: The owned zeroizing array remains valid through return.
            Ok(bytes) => buffer_packet(&env, unsafe {
                haze_vault_export_tex_extension(bytes.as_ptr(), bytes.len())
            }),
            Err(status) => native_packet(&env, status, &[]).unwrap_or(ptr::null_mut()),
        }
    }))
    .unwrap_or(ptr::null_mut())
}

/// Publish only the fixed encrypted vault filename using Android API 30's
/// atomic no-replace rename. App SELinux policy prohibits hard links.
/// Status: 0 published, 1 target exists, 2 unsupported, 3 storage/input failure.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_publishVaultRecord<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    directory: JByteArray<'local>,
    temporary: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        let bounded = |array: &JByteArray<'_>, maximum| {
            let length = env.get_array_length(array).ok()?;
            if length <= 0 || length as usize > maximum {
                return None;
            }
            env.convert_byte_array(array).ok()
        };
        let Some(directory) = bounded(&directory, 4096) else {
            return 3;
        };
        let Some(temporary) = bounded(&temporary, 64) else {
            return 3;
        };
        if !directory.starts_with(b"/")
            || !temporary.starts_with(b".vault-")
            || !temporary.ends_with(b".tmp")
            || temporary.len() <= 11
            || !temporary[7..temporary.len() - 4]
                .iter()
                .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_'))
        {
            return 3;
        }
        let (Ok(directory), Ok(temporary)) = (CString::new(directory), CString::new(temporary))
        else {
            return 3;
        };
        publish_vault_record(&directory, &temporary).unwrap_or(3)
    }))
    .unwrap_or(3)
}

fn publish_vault_record(directory: &CString, temporary: &CString) -> Option<jint> {
    // SAFETY: Both C strings are bounded, NUL-terminated and live through the
    // call. Owned Files close each successfully opened descriptor exactly once.
    let directory_fd = unsafe {
        libc::open(
            directory.as_ptr(),
            libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
        )
    };
    if directory_fd < 0 {
        return None;
    }
    let directory = unsafe { File::from_raw_fd(directory_fd) };
    let source_fd = unsafe {
        libc::openat(
            directory.as_raw_fd(),
            temporary.as_ptr(),
            libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
        )
    };
    if source_fd < 0 {
        return None;
    }
    let source = unsafe { File::from_raw_fd(source_fd) };
    let metadata = source.metadata().ok()?;
    if !metadata.is_file()
        || metadata.len() != 119
        || metadata.nlink() != 1
        || metadata.uid() != unsafe { libc::getuid() }
        || metadata.mode() & 0o077 != 0
    {
        return None;
    }
    // The same opened directory anchors both names. An existing regular file,
    // directory or symlink is preserved by the kernel, without a check/use race.
    let result = unsafe {
        libc::renameat2(
            directory.as_raw_fd(),
            temporary.as_ptr(),
            directory.as_raw_fd(),
            c"vault.bin".as_ptr(),
            libc::RENAME_NOREPLACE as libc::c_uint,
        )
    };
    if result == 0 {
        return Some(0);
    }
    Some(match std::io::Error::last_os_error().raw_os_error() {
        Some(libc::EEXIST) => 1,
        Some(libc::ENOSYS | libc::EOPNOTSUPP | libc::EINVAL) => 2,
        _ => 3,
    })
}
