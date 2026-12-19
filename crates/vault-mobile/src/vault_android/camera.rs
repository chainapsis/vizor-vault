//! JNI relay for the process camera slot: snapshot bytes and reserve reply.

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
