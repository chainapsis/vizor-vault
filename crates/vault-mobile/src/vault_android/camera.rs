//! JNI relay for the process camera slot, S8d frame policy and delivery ack.

use super::session::lifecycle_packet;
use super::*;

fn camera_packet(env: &JNIEnv<'_>, snapshot: VaultCameraSnapshot) -> jbyteArray {
    let mut payload = [0_u8; 40];
    payload[..8].copy_from_slice(&snapshot.ticket.to_be_bytes());
    payload[8..16].copy_from_slice(&snapshot.consumer_epoch.to_be_bytes());
    payload[16..20].copy_from_slice(&snapshot.phase.to_be_bytes());
    payload[20..24].copy_from_slice(&snapshot.purpose.to_be_bytes());
    payload[24..28].copy_from_slice(&snapshot.actions.to_be_bytes());
    payload[28..32].copy_from_slice(&snapshot.refusal.to_be_bytes());
    payload[32..36].copy_from_slice(&snapshot.revision.to_be_bytes());
    payload[36..].copy_from_slice(&snapshot.fault.to_be_bytes());
    let Ok(output) = env.new_byte_array(40) else {
        return ptr::null_mut();
    };
    match env.set_byte_array_region(&output, 0, &payload.map(|byte| byte as i8)) {
        Ok(()) => output.into_raw(),
        Err(_) => ptr::null_mut(),
    }
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_cameraSnapshot<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    camera: jlong,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        camera_packet(
            &env,
            vault_camera_snapshot(u64::try_from(camera).unwrap_or(0)),
        )
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_cameraReserve<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    ticket: jlong,
    view_id: jlong,
    now_ms: jlong,
    facts: jint,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let result = match (
            u64::try_from(ticket),
            u64::try_from(now_ms),
            u32::try_from(facts),
        ) {
            (Ok(ticket), Ok(now_ms), Ok(facts)) => {
                vault_camera_reserve(ticket, view_id, now_ms, facts)
            }
            _ => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
        };
        lifecycle_packet(&env, &result)
    }))
    .unwrap_or(ptr::null_mut())
}
fn camera_frame_packet(env: &JNIEnv<'_>, result: VaultCameraFrameResult) -> jbyteArray {
    let mut payload = [0_u8; 64];
    payload[..4].copy_from_slice(&result.status.to_be_bytes());
    payload[4..8].copy_from_slice(&result.effects.to_be_bytes());
    payload[8..12].copy_from_slice(&result.reply.to_be_bytes());
    payload[12..16].copy_from_slice(&result.flags.to_be_bytes());
    payload[16..24].copy_from_slice(&result.ticket.to_be_bytes());
    payload[24..32].copy_from_slice(&result.wake_ms.to_be_bytes());
    payload[32..36].copy_from_slice(&result.outcome.to_be_bytes());
    payload[36..40].copy_from_slice(&result.error.to_be_bytes());
    payload[40..44].copy_from_slice(&result.error_status.to_be_bytes());
    payload[44..48].copy_from_slice(&result.purpose.to_be_bytes());
    payload[48..56].copy_from_slice(&result.claim.to_be_bytes());
    payload[56..60].copy_from_slice(&result.unique_fragments.to_be_bytes());
    payload[60..].copy_from_slice(&result.expected_fragments.to_be_bytes());
    let Ok(output) = env.new_byte_array(64) else {
        return ptr::null_mut();
    };
    match env.set_byte_array_region(&output, 0, &payload.map(|byte| byte as i8)) {
        Ok(()) => output.into_raw(),
        Err(_) => ptr::null_mut(),
    }
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_cameraFrame<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    camera: jlong,
    consumer_epoch: jlong,
    bytes: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let camera = u64::try_from(camera).unwrap_or(0);
        let consumer_epoch = u64::try_from(consumer_epoch).unwrap_or(0);
        let length = match env.get_array_length(&bytes) {
            Ok(length) if length >= 0 => length as usize,
            _ => {
                return camera_frame_packet(
                    &env,
                    vault_camera_frame(camera, consumer_epoch, ptr::null(), usize::MAX),
                );
            }
        };
        if length > crate::viewing_api::camera::MAX_CAMERA_FRAME_INPUT_BYTES {
            return camera_frame_packet(
                &env,
                vault_camera_frame(camera, consumer_epoch, ptr::null(), length),
            );
        }
        if length == 0 {
            return camera_frame_packet(
                &env,
                vault_camera_frame(camera, consumer_epoch, ptr::null(), 0),
            );
        }
        let Ok(input) = env.convert_byte_array(&bytes).map(Zeroizing::new) else {
            return ptr::null_mut();
        };
        // SAFETY: The owned zeroizing copy stays immutable for this call.
        let result = vault_camera_frame(camera, consumer_epoch, input.as_ptr(), input.len());
        camera_frame_packet(&env, result)
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_cameraFrameDelivered<'local>(
    _env: JNIEnv<'local>,
    _object: JObject<'local>,
    camera: jlong,
    claim: jlong,
    delivered: jint,
) -> jint {
    catch_unwind(|| {
        vault_camera_frame_delivered(
            u64::try_from(camera).unwrap_or(0),
            u64::try_from(claim).unwrap_or(0),
            u32::try_from(delivered).unwrap_or(0),
        ) as jint
    })
    .unwrap_or(VaultNativeStatus::Internal as jint)
}
