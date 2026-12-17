//! Scan, classify and verify address candidates over JNI.

use super::*;

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_beginAddressScan<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        owned_lease_packet(&env, vault_address_scan_begin(), |handle| {
            vault_native_cancel_handle(handle)
        })
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_classifyAddressCandidate<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    address: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let maximum = vault_core::address_check::MAX_ADDRESS_RECOGNITION_BYTES;
        let result = match env.get_array_length(&address) {
            Ok(count) if count as usize > maximum => {
                address_api::VaultAddressClassificationResult::failure(
                    VaultNativeStatus::ResourceLimit,
                )
            }
            _ => match address_bytes(&env, &address, maximum) {
                // SAFETY: Bounded zeroizing address storage outlives the native call.
                Ok(bytes) => unsafe {
                    vault_address_classify_candidate(bytes.as_ptr(), bytes.len())
                },
                Err(status) => address_api::VaultAddressClassificationResult::failure(status),
            },
        };
        let mut packet = Zeroizing::new([0u8; 16]);
        for (index, value) in [
            result.category,
            result.detected_network,
            result.address_kind,
            result.receiver_mask,
        ]
        .into_iter()
        .enumerate()
        {
            packet[index * 4..index * 4 + 4].copy_from_slice(&value.to_be_bytes());
        }
        native_packet(&env, result.status, packet.as_slice()).unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_verifyVaultAddress<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    handle: JByteArray<'local>,
    address: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(handle) = native_token(&env, &handle) else {
            return ptr::null_mut();
        };
        let result = match address_bytes(
            &env,
            &address,
            vault_core::address_check::MAX_SCANNED_ADDRESS_BYTES,
        ) {
            // SAFETY: The owned zeroizing input remains immutable through return.
            Ok(address) => unsafe {
                vault_custody_verify_address(handle.clone(), address.as_ptr(), address.len())
            },
            Err(status) => address_api::VaultAddressVerificationResult::failure(status),
        };
        address_api::deliver_address_result(
            result,
            handle,
            |status, packet| native_packet(&env, status, packet),
            |handle| vault_native_cancel_handle(handle),
        )
        .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}
