//! Scan, classify and verify address candidates over JNI.

use super::*;

/// Same packet as `lifecycleEvent`. An array Rust cannot read is not an address.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_flowFragment<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    fragment: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let bytes =
            address_bytes(&env, &fragment, crate::MAX_ADDRESS_SCAN_INPUT_BYTES).unwrap_or_default();
        // SAFETY: The bounded zeroizing copy remains immutable through return.
        let result = unsafe { vault_flow_fragment(ticket as u64, bytes.as_ptr(), bytes.len()) };
        session::lifecycle_packet(&env, &result)
    }))
    .unwrap_or(ptr::null_mut())
}

/// The phase in the high half and the refusal status in the low half.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_flowSnapshot(
    _env: JNIEnv<'_>,
    _object: JObject<'_>,
    ticket: jlong,
) -> jlong {
    crate::ffi_guard(
        || {
            let flow = vault_flow_snapshot(ticket as u64);
            jlong::from(flow.phase) << 32 | jlong::from(flow.refusal)
        },
        || {
            (jlong::from(crate::viewing_api::address_flow::FLOW_DRAINED) << 32)
                | jlong::from(crate::VaultNativeStatus::Internal as u32)
        },
    )
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_classifyAddressCandidate<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    address: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let maximum = vizor_vault_core::address_check::MAX_ADDRESS_RECOGNITION_BYTES;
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

/// A packet JNI could not deliver reads as null, and native reports that as a
/// result it could not decode.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_addressVerify<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let ticket = ticket as u64;
        address_api::deliver_address_result(
            vault_address_verify(ticket),
            ticket,
            |status, packet| native_packet(&env, status, packet),
            crate::viewing_api::address_flow::result_undelivered,
        )
        .unwrap_or(ptr::null_mut())
    }))
    .unwrap_or(ptr::null_mut())
}
