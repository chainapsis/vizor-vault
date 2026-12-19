//! Direct JNI relay for Rust `vault_credential_authorized_read` (post-grant reads for kinds 4..=7).

use super::*;
use zeroize::Zeroizing;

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

fn work_packet(env: &JNIEnv<'_>, work: VaultCredentialWork) -> jbyteArray {
    let mut payload = Zeroizing::new(Vec::with_capacity(16 + work.bytes.len));
    payload.extend_from_slice(&(work.status as u32).to_be_bytes());
    payload.extend_from_slice(&work.work.to_be_bytes());
    payload.extend_from_slice(&work.revision.to_be_bytes());
    payload.extend_from_slice(&(work.bytes.len as u32).to_be_bytes());
    if work.bytes.len > 0 && !work.bytes.data.is_null() {
        // SAFETY: `work.bytes` is owned by this call until `vault_mobile_free` below.
        let slice = unsafe { std::slice::from_raw_parts(work.bytes.data, work.bytes.len) };
        payload.extend_from_slice(slice);
    }
    // SAFETY: releases the Rust-allocated work buffer after copying into `payload`.
    unsafe { crate::vault_mobile_free(work.bytes) };
    env.byte_array_from_slice(&payload)
        .map(|array| array.into_raw())
        .unwrap_or(ptr::null_mut())
}

/// Executes a bounded post-grant authorized read (kinds 4..=7, including phrase borrow seam).
/// Returns `[status:4][work:4][revision:4][len:4][bytes...]` (80-byte record on success).
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_credentialAuthorizedRead<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    root: JByteArray<'local>,
    intent: JByteArray<'local>,
    now_ms: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let (Ok(ticket), Ok(now_ms)) = (u64::try_from(ticket), u64::try_from(now_ms)) else {
            return ptr::null_mut();
        };
        let Ok(root) = bounded_array(&env, &root, 256) else {
            return ptr::null_mut();
        };
        let Ok(intent) = bounded_array(&env, &intent, 33) else {
            return ptr::null_mut();
        };
        if intent.len() != 33 {
            return ptr::null_mut();
        }
        // SAFETY: `root` and `intent` remain valid for the duration of this synchronous call.
        let work = unsafe {
            crate::vault_credential_authorized_read(
                ticket,
                root.as_ptr(),
                root.len(),
                intent.as_ptr(),
                intent.len(),
                now_ms,
            )
        };
        work_packet(&env, work)
    }))
    .unwrap_or(ptr::null_mut())
}
