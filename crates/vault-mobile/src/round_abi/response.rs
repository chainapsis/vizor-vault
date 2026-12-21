use super::*;
use crate::round_api::RoundDeliveryState;

#[unsafe(no_mangle)]
pub extern "C" fn vault_round_redisplay(
    response: VaultRoundResponseHandle,
    now_ms: u64,
) -> VaultRoundDisplayResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            if let Err(status) = round_api::validate_now_ms(now_ms) {
                return VaultRoundDisplayResult::error(status);
            }
            let snapshot = match round_api::redisplay(&response.into_typed(), now_ms) {
                Ok(value) => value,
                Err(status) => return VaultRoundDisplayResult::error(status),
            };
            let source = snapshot.metadata();
            if source.is_empty() || source.len() > crate::display::MAX_RESPONSE_METADATA_BYTES {
                return VaultRoundDisplayResult::error(VaultNativeStatus::ResponseLimit);
            }
            let mut copied = Vec::new();
            #[cfg(test)]
            if FAIL_RESPONSE_COPY.with(|fault| fault.replace(false)) {
                return VaultRoundDisplayResult::error(VaultNativeStatus::ResourceLimit);
            }
            if copied.try_reserve_exact(source.len()).is_err() {
                return VaultRoundDisplayResult::error(VaultNativeStatus::ResourceLimit);
            }
            copied.extend_from_slice(source);
            drop(snapshot);
            VaultRoundDisplayResult {
                status: VaultNativeStatus::Ok,
                metadata_json: crate::into_buffer(copied),
            }
        },
        || VaultRoundDisplayResult::error(VaultNativeStatus::Internal),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_round_response_frame(
    response: VaultRoundResponseHandle,
    index: u32,
) -> VaultRoundFrameResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            let snapshot = match round_api::response_frame(&response.into_typed(), index as usize) {
                Ok(value) => value,
                Err(status) => return VaultRoundFrameResult::error(status),
            };
            let source = snapshot.modules();
            let side = snapshot.side();
            let frame_count = snapshot.frame_count();
            if source.is_empty()
                || source.len() > MAX_OUTPUT_BYTES
                || !(21..=crate::display::MAX_SIDE).contains(&side)
                || side % 4 != 1
                || source.len() != (side * side).div_ceil(8)
                // Every legal side is odd, so the last byte has one module.
                || source[source.len() - 1] & 0x7f != 0
                || snapshot.index() != index as usize
                // The snapshot already validated the absolute slot. The
                // frame count belongs to its density cycle.
                || !(1..=crate::display::MAX_PLAYBACK_FRAMES).contains(&frame_count)
            {
                return VaultRoundFrameResult::error(VaultNativeStatus::ResponseLimit);
            }
            let Ok(frame_count) = u32::try_from(frame_count) else {
                return VaultRoundFrameResult::error(VaultNativeStatus::ResponseLimit);
            };
            let Ok(side) = u32::try_from(side) else {
                return VaultRoundFrameResult::error(VaultNativeStatus::ResponseLimit);
            };
            let mut copied = Vec::new();
            #[cfg(test)]
            if FAIL_RESPONSE_COPY.with(|fault| fault.replace(false)) {
                return VaultRoundFrameResult::error(VaultNativeStatus::ResourceLimit);
            }
            if copied.try_reserve_exact(source.len()).is_err() {
                return VaultRoundFrameResult::error(VaultNativeStatus::ResourceLimit);
            }
            copied.extend_from_slice(source);
            drop(snapshot);
            VaultRoundFrameResult {
                status: VaultNativeStatus::Ok,
                modules: crate::into_buffer(copied),
                index,
                frame_count,
                side,
            }
        },
        || VaultRoundFrameResult::error(VaultNativeStatus::Internal),
    )
}

fn delivery_state(value: RoundDeliveryState) -> u32 {
    match value {
        RoundDeliveryState::AwaitingExplicitAcknowledgement => 1,
        RoundDeliveryState::Completed => 3,
        RoundDeliveryState::DeliveryLost => 4,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_round_mark_delivery_lost(
    response: VaultRoundResponseHandle,
) -> VaultRoundDeliveryResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || match round_api::mark_delivery_lost(&response.into_typed()) {
            Ok(value) => VaultRoundDeliveryResult {
                status: VaultNativeStatus::Ok,
                delivery_state: delivery_state(value),
            },
            Err(status) => VaultRoundDeliveryResult::error(status),
        },
        || VaultRoundDeliveryResult::error(VaultNativeStatus::Internal),
    )
}
