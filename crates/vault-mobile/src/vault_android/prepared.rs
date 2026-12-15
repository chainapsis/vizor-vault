//! Additive JNI handoff entries for the coordinated native cutover.

use super::*;
use crate::round_abi::prepared_packets::{commit_bytes, deliver_prepared};

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_roundPrepareHidden<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    hidden: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match native_token(&env, &hidden) {
            Ok(hidden) => vault_round_prepare_hidden(hidden),
            Err(status) => VaultRoundPreparedResult::error(status),
        };
        deliver_prepared(
            result,
            |status, packet| native_packet(&env, status, packet),
            |candidate| {
                let _ = vault_round_abort_prepared(candidate);
            },
        )
        .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_roundPreparedReview<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    candidate: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let candidate = match native_token(&env, &candidate) {
            Ok(value) => value,
            Err(status) => return native_packet(&env, status, &[0; 64]).unwrap_or(ptr::null_mut()),
        };
        let result = NativeRoundReviewBuffer(vault_round_prepared_review(candidate));
        let mut output = Zeroizing::new(Vec::new());
        if output.try_reserve_exact(64).is_err() {
            return ptr::null_mut();
        }
        output.extend_from_slice(&result.0.review.bytes);
        output.extend_from_slice(&result.0.review_binding);
        if result.0.status == VaultNativeStatus::Ok {
            if result.0.review_json.data.is_null()
                || result.0.review_json.len == 0
                || result.0.review_json.len > MAX_OUTPUT_BYTES
                || output.try_reserve_exact(result.0.review_json.len).is_err()
            {
                return ptr::null_mut();
            }
            // SAFETY: the guarded C result owns the readable allocation until
            // this call returns; the exact bounded bytes are copied once.
            output.extend_from_slice(unsafe {
                std::slice::from_raw_parts(result.0.review_json.data, result.0.review_json.len)
            });
        }
        native_packet(&env, result.0.status, &output).unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_roundCommitPrepared<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    candidate: JByteArray<'local>,
    binding: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (
            native_token(&env, &candidate),
            fixed_bytes::<32>(&env, &binding),
        ) {
            (Ok(candidate), Ok(binding)) => {
                // SAFETY: the exact owned binding is stable and readable.
                unsafe { vault_round_commit_prepared(candidate, binding.as_ptr(), binding.len()) }
            }
            (Err(status), _) | (_, Err(status)) => VaultRoundCommitResult::error(status),
        };
        // A failed allocation leaves the exact Rust receipt for reconciliation.
        // It must never imply an uncommitted request or automatically rescan.
        native_packet(&env, result.status, commit_bytes(&result).as_slice())
            .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_roundPreparedState<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    candidate: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match native_token(&env, &candidate) {
            Ok(candidate) => vault_round_prepared_state(candidate),
            Err(status) => VaultRoundCommitResult::error(status),
        };
        native_packet(&env, result.status, commit_bytes(&result).as_slice())
            .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_roundAbortPrepared<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    candidate: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match native_token(&env, &candidate) {
            Ok(candidate) => vault_round_abort_prepared(candidate),
            Err(status) => VaultRoundAbortResult {
                status,
                retained: 0,
            },
        };
        native_packet(&env, result.status, &result.retained.to_be_bytes())
            .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}
