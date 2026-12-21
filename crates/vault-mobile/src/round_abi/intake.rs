use super::*;
use crate::{
    SessionOwner,
    round_api::{
        RoundHiddenOutcome, RoundScanFrameResult, RoundScanFrameStatus, RoundScanHandle,
        RoundScanPhase,
    },
};
use std::sync::Mutex;

/// Starts the product signing-round scanner with the native-selected network and
/// closed native policy. No caller controls policy or resource limits.
#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_round_scan_begin() -> VaultRoundScanResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            let limits = match closed_round_limits() {
                Ok(limits) => limits,
                Err(status) => return VaultRoundScanResult::error(status),
            };
            match round_api::scan_begin_supported(crate::selected_network(), limits) {
                Ok(value) => VaultRoundScanResult {
                    status: VaultNativeStatus::Ok,
                    scan: value.scan.into_token(),
                    unique_fragments: 0,
                    expected_fragments: 0,
                    frame_state: if value.replacement_candidate { 4 } else { 0 },
                    frame_reply: 0,
                },
                Err(status) => VaultRoundScanResult::error(status),
            }
        },
        || VaultRoundScanResult::error(VaultNativeStatus::Internal),
    )
}

fn scan_frame_result(scan: RoundScanHandle, value: RoundScanFrameResult) -> VaultRoundScanResult {
    let (status, unique_fragments, expected_fragments, frame_state) = match value.status {
        RoundScanFrameStatus::Refused { reply } => {
            let _ = reply;
            (VaultNativeStatus::Pending, 0, 0, 0)
        }
        RoundScanFrameStatus::Incomplete {
            unique_fragments,
            expected_fragments,
        } => (
            VaultNativeStatus::Pending,
            unique_fragments,
            expected_fragments,
            FRAME_INCOMPLETE,
        ),
        RoundScanFrameStatus::Duplicate {
            unique_fragments,
            expected_fragments,
        } => (
            VaultNativeStatus::Pending,
            unique_fragments,
            expected_fragments,
            FRAME_DUPLICATE,
        ),
        RoundScanFrameStatus::RequestReady {
            unique_fragments,
            expected_fragments,
        } => (
            VaultNativeStatus::Ok,
            unique_fragments,
            expected_fragments,
            FRAME_READY,
        ),
    };
    VaultRoundScanResult {
        status,
        scan: scan.into_token(),
        unique_fragments,
        expected_fragments,
        frame_state,
        frame_reply: value.reply,
    }
}

/// Transfers the unified flow's stored request candidate into round-zero intake
/// and replays that first frame exactly once. Native keeps no candidate bytes.
pub(crate) fn adopt_unified_round_ticket(ticket: u64) -> VaultRoundScanResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            let limits = match closed_round_limits() {
                Ok(limits) => limits,
                Err(status) => return VaultRoundScanResult::error(status),
            };
            let candidate = match viewing_api::unified_flow::begin_round_adopt(ticket) {
                Ok(candidate) => candidate,
                Err(status) => {
                    viewing_api::unified_flow::round_adopt_failed(ticket, status);
                    return VaultRoundScanResult::error(status);
                }
            };
            let bytes = candidate.as_slice();
            let is_binary = vault_protocol::is_binary_qr_frame_prefix(bytes);
            if is_binary {
                if !vault_protocol::binary_qr_message_type(bytes).is_request() {
                    let status = VaultNativeStatus::UnsupportedRequest;
                    viewing_api::unified_flow::round_adopt_failed(ticket, status);
                    return VaultRoundScanResult::error(status);
                }
            } else {
                let Ok(fragment) = std::str::from_utf8(bytes) else {
                    viewing_api::unified_flow::round_adopt_failed(
                        ticket,
                        VaultNativeStatus::InvalidInput,
                    );
                    return VaultRoundScanResult::error(VaultNativeStatus::InvalidInput);
                };
                if !vault_protocol::ur_message_type(fragment).is_request()
                    || fragment.bytes().any(|byte| byte.is_ascii_uppercase())
                {
                    let status = crate::unsupported_request_status(fragment);
                    viewing_api::unified_flow::round_adopt_failed(ticket, status);
                    return VaultRoundScanResult::error(status);
                }
            }
            let adopted = {
                let mut viewing = match viewing_api::healthy_lock() {
                    Ok(value) => value,
                    Err(_) => return VaultRoundScanResult::error(VaultNativeStatus::Internal),
                };
                let mut session = match OWNER
                    .get_or_init(|| Mutex::new(SessionOwner::default()))
                    .lock()
                {
                    Ok(value) => value,
                    Err(_) => return VaultRoundScanResult::error(VaultNativeStatus::Internal),
                };
                round_api::adopt_unified_ticket_supported_locked(
                    &mut viewing,
                    &mut session,
                    ticket,
                    limits,
                )
            };
            let begun = match adopted {
                Ok(value) => value,
                Err(status) => {
                    viewing_api::unified_flow::round_adopt_failed(ticket, status);
                    return VaultRoundScanResult::error(status);
                }
            };
            match round_api::replay_unified_first_fragment(&begun.scan, bytes) {
                Ok(value) => {
                    let (ready, unique, expected) = match value.status {
                        RoundScanFrameStatus::RequestReady {
                            unique_fragments,
                            expected_fragments,
                        } => (true, unique_fragments, expected_fragments),
                        RoundScanFrameStatus::Incomplete {
                            unique_fragments,
                            expected_fragments,
                        }
                        | RoundScanFrameStatus::Duplicate {
                            unique_fragments,
                            expected_fragments,
                        } => (false, unique_fragments, expected_fragments),
                        RoundScanFrameStatus::Refused { .. } => (false, 0, 0),
                    };
                    viewing_api::unified_flow::round_adopt_succeeded(
                        ticket, ready, unique, expected,
                    );
                    let mut result = scan_frame_result(begun.scan, value);
                    // Replay is internal to adoption: only a camera frame call
                    // carries a VAULT_CAMERA_FRAME_* reply (C header contract).
                    result.frame_reply = 0;
                    result
                }
                Err(status) => {
                    viewing_api::unified_flow::round_adopt_failed(ticket, status);
                    VaultRoundScanResult::error(status)
                }
            }
        },
        || VaultRoundScanResult::error(VaultNativeStatus::Internal),
    )
}

/// Transfers the unified flow's stored request candidate into round-zero intake.
#[unsafe(no_mangle)]
pub extern "C" fn vault_unified_scan_adopt_round(ticket: u64) -> VaultRoundScanResult {
    crate::ffi_guard(
        || {
            let _network_entry = crate::network_api::entry();
            adopt_unified_round_ticket(ticket)
        },
        || VaultRoundScanResult::error(crate::VaultNativeStatus::Internal),
    )
}

/// # Safety
/// `fragment` must identify a valid, readable region that remains unchanged for
/// `len` bytes during this call, with no concurrent mutation.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_round_scan_frame(
    scan: VaultNativeToken,
    fragment: *const u8,
    len: usize,
) -> VaultRoundScanResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || {
            if fragment.is_null() || len == 0 || len > MAX_UR_FRAGMENT_BYTES {
                return VaultRoundScanResult::error(if len > MAX_UR_FRAGMENT_BYTES {
                    VaultNativeStatus::ResourceLimit
                } else {
                    VaultNativeStatus::InvalidInput
                });
            }
            // SAFETY: Pointer and length bounds were checked, and the caller
            // contract keeps this region valid and unchanged without concurrent
            // mutation.
            let bytes = unsafe { std::slice::from_raw_parts(fragment, len) };
            let is_binary = vault_protocol::is_binary_qr_frame_prefix(bytes);
            if !is_binary && std::str::from_utf8(bytes).is_err() {
                return VaultRoundScanResult::error(VaultNativeStatus::InvalidInput);
            }
            let scan_handle = RoundScanHandle::from_token(scan);
            match round_api::scan_frame_bytes(&scan_handle, bytes) {
                Ok(value) => scan_frame_result(scan_handle, value),
                Err(status) => VaultRoundScanResult::error(status),
            }
        },
        || VaultRoundScanResult::error(VaultNativeStatus::Internal),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_round_scan_status(scan: VaultNativeToken) -> VaultRoundScanStatusResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || match round_api::scan_status(&RoundScanHandle::from_token(scan)) {
            Ok(value) => VaultRoundScanStatusResult {
                status: VaultNativeStatus::Ok,
                phase: match value.phase {
                    RoundScanPhase::Collecting => 1,
                    RoundScanPhase::Receiving => 2,
                    RoundScanPhase::AwaitingCameraStop => 3,
                    RoundScanPhase::AwaitingHiddenAcknowledgement => 4,
                    RoundScanPhase::Preparing => 5,
                },
                unique_fragments: value.unique_fragments,
                expected_fragments: value.expected_fragments,
            },
            Err(status) => VaultRoundScanStatusResult::error(status),
        },
        || VaultRoundScanStatusResult::error(VaultNativeStatus::Internal),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_round_acknowledge_hidden(
    hidden: VaultNativeToken,
) -> VaultRoundHiddenAcknowledgeResult {
    let _network_entry = crate::network_api::entry();
    catch_result(
        || match round_api::acknowledge_hidden(&RoundHiddenHandle::from_token(hidden)) {
            Ok(RoundHiddenOutcome::Reviewed(value)) => {
                VaultRoundHiddenAcknowledgeResult::reviewed(value, 1)
            }
            Ok(RoundHiddenOutcome::ReviewedReplacement(value)) => {
                VaultRoundHiddenAcknowledgeResult::reviewed(value, 3)
            }
            Ok(RoundHiddenOutcome::Replay(value)) => VaultRoundHiddenAcknowledgeResult {
                status: VaultNativeStatus::Ok,
                outcome: 2,
                review: empty_token(),
                request_retire: empty_token(),
                terminal_cancel: empty_token(),
                response: value.response.into(),
            },
            Err(status) => VaultRoundHiddenAcknowledgeResult::error(status),
        },
        || VaultRoundHiddenAcknowledgeResult::error(VaultNativeStatus::Internal),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_round_cancel_intake(scan: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    if crate::viewing_api::cleanup_if_poisoned() {
        return VaultNativeStatus::Internal;
    }
    catch_result(
        || {
            round_api::cancel_intake(&RoundScanHandle::from_token(scan))
                .map_or_else(|e| e, |()| VaultNativeStatus::Ok)
        },
        || VaultNativeStatus::Internal,
    )
}
