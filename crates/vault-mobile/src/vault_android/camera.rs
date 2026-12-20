//! JNI relay for the process camera slot, S8d frame policy and delivery ack.

use super::session::lifecycle_packet;
use super::*;

fn camera_packet(env: &JNIEnv<'_>, snapshot: VaultCameraSnapshot) -> jbyteArray {
    fixed_packet(env, &snapshot.android_packet())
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
    fixed_packet(env, &result.android_packet())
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
