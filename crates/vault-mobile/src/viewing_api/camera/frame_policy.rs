use super::*;

pub(super) struct NormalizedFrame {
    pub(super) bytes: Zeroizing<Vec<u8>>,
    pub(super) hash: [u8; 32],
    pub(super) empty: bool,
    pub(super) valid_utf8: bool,
    pub(super) non_ascii: bool,
    pub(super) bounded: bool,
}

pub(super) fn normalize_frame(raw: &[u8]) -> NormalizedFrame {
    let valid_utf8 = std::str::from_utf8(raw).is_ok();
    let mut bytes = Zeroizing::new(raw.to_vec());
    if raw.starts_with(b"UR:") {
        bytes.make_ascii_lowercase();
    }
    let empty = bytes.is_empty();
    let non_ascii = bytes.iter().any(|byte| !byte.is_ascii());
    let bounded = bytes.len() <= vault_protocol::MAX_UR_FRAGMENT_BYTES;
    let hash: [u8; 32] = Sha256::digest(bytes.as_slice()).into();
    NormalizedFrame {
        bytes,
        hash,
        empty,
        valid_utf8,
        non_ascii,
        bounded,
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum FrameAction {
    Ignore,
    Unsupported,
    Fatal(u32),
    Submit,
}

pub(super) fn decide_frame(purpose: u32, frame: &NormalizedFrame) -> FrameAction {
    match purpose {
        VAULT_CAMERA_PURPOSE_REQUEST_REVIEW => {
            if frame.empty || !frame.valid_utf8 || frame.non_ascii {
                FrameAction::Fatal(VAULT_CAMERA_FRAME_ERROR_INVALID_FRAME)
            } else if !frame.bounded {
                FrameAction::Fatal(VAULT_CAMERA_FRAME_ERROR_RESOURCE_LIMIT)
            } else {
                FrameAction::Submit
            }
        }
        VAULT_CAMERA_PURPOSE_UNIFIED => {
            if frame.empty {
                FrameAction::Ignore
            } else if !frame.valid_utf8 || (frame.non_ascii && !frame.bounded) {
                FrameAction::Fatal(VAULT_CAMERA_FRAME_ERROR_INVALID_FRAME)
            } else if frame.non_ascii {
                FrameAction::Unsupported
            } else if !frame.bounded {
                FrameAction::Fatal(VAULT_CAMERA_FRAME_ERROR_RESOURCE_LIMIT)
            } else {
                FrameAction::Submit
            }
        }
        VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS => {
            if frame.empty || !frame.valid_utf8 || frame.non_ascii || !frame.bounded {
                FrameAction::Ignore
            } else {
                FrameAction::Submit
            }
        }
        _ => FrameAction::Ignore,
    }
}

pub(super) fn frame_result(outcome: u32, purpose: u32) -> VaultCameraFrameResult {
    VaultCameraFrameResult {
        outcome,
        purpose,
        ..VaultCameraFrameResult::default()
    }
}

pub(super) fn frame_failure(
    status: VaultNativeStatus,
    error: u32,
    purpose: u32,
) -> VaultCameraFrameResult {
    VaultCameraFrameResult {
        status: status as u32,
        outcome: VAULT_CAMERA_FRAME_FATAL,
        error,
        purpose,
        ..VaultCameraFrameResult::default()
    }
}

pub(super) fn frame_lifecycle_result(
    outcome: u32,
    purpose: u32,
    claim: u64,
    lifecycle: VaultLifecycleResult,
    error_status: VaultNativeStatus,
    unique_fragments: u32,
    expected_fragments: u32,
) -> VaultCameraFrameResult {
    VaultCameraFrameResult {
        status: lifecycle.status as u32,
        effects: lifecycle.effects,
        dirty_owners: lifecycle.dirty_owners,
        reply: lifecycle.reply,
        flags: lifecycle.flags,
        ticket: lifecycle.ticket,
        wake_ms: lifecycle.wake_ms,
        outcome,
        error: VAULT_CAMERA_FRAME_ERROR_NONE,
        error_status: error_status as u32,
        purpose,
        claim,
        unique_fragments,
        expected_fragments,
    }
}

/// Why this slot may admit a frame: zero admitted, one paused, two ignored.
pub(super) fn frame_slot_state(slot: &Slot, camera: u64, epoch: u64) -> u32 {
    if slot.camera_id == 0
        || u64::from(slot.camera_id) != camera
        || slot.consumer_epoch != epoch
        || !slot.live()
        || slot.fault != VAULT_CAMERA_FAULT_NONE
        || slot.close_pending
    {
        return 2;
    }
    if slot.phase == VAULT_CAMERA_PHASE_PAUSED {
        return 1;
    }
    if !slot.running() { 2 } else { 0 }
}

pub(super) fn frame_hash_claim(camera: u64, epoch: u64, purpose: u32, token: u64, hash: [u8; 32]) {
    if let Ok(mut owner) = healthy_lock()
        && let Some(slot) = owner.scans.camera.slot.as_mut()
        && slot.camera_id != 0
        && u64::from(slot.camera_id) == camera
        && slot.consumer_epoch == epoch
        && slot.purpose == purpose
        && slot
            .frame_claim
            .as_ref()
            .is_some_and(|claim| claim.token == token)
    {
        slot.frame_hash = Some(hash);
    }
}

pub(super) fn frame_inner(
    camera: u64,
    consumer_epoch: u64,
    bytes_ptr: *const u8,
    len: usize,
) -> VaultCameraFrameResult {
    let _network_entry = crate::network_api::entry();
    if camera == 0 || camera > u64::from(u32::MAX) || consumer_epoch == 0 {
        return frame_result(VAULT_CAMERA_FRAME_IGNORED, 0);
    }
    let Ok(mut owner) = healthy_lock() else {
        return frame_failure(
            VaultNativeStatus::Internal,
            VAULT_CAMERA_FRAME_ERROR_NATIVE,
            0,
        );
    };
    let Some(slot) = owner.scans.camera.slot.as_mut() else {
        return frame_result(VAULT_CAMERA_FRAME_IGNORED, 0);
    };
    let state = frame_slot_state(slot, camera, consumer_epoch);
    if state == 2 {
        return frame_result(VAULT_CAMERA_FRAME_IGNORED, slot.purpose);
    }
    if state == 1 {
        return frame_result(VAULT_CAMERA_FRAME_PAUSED, slot.purpose);
    }
    if slot.frame_claim.is_some() {
        return frame_result(VAULT_CAMERA_FRAME_BUSY, slot.purpose);
    }
    let seq = slot.frame_seq.wrapping_add(1);
    let seq = if seq == 0 { 1 } else { seq };
    slot.frame_seq = seq;
    let token = (u64::from(slot.camera_id) << 32) | u64::from(seq);
    let claim = FrameClaim {
        token,
        epoch: consumer_epoch,
        purpose: slot.purpose,
        owner_ticket: slot.owner_ticket,
    };
    slot.frame_claim = Some(claim);
    drop(owner);

    if len > MAX_CAMERA_FRAME_INPUT_BYTES || (bytes_ptr.is_null() && len != 0) {
        let error = if len > MAX_CAMERA_FRAME_INPUT_BYTES {
            VAULT_CAMERA_FRAME_ERROR_RESOURCE_LIMIT
        } else {
            VAULT_CAMERA_FRAME_ERROR_INVALID_FRAME
        };
        let mut result = frame_failure(VaultNativeStatus::InvalidInput, error, claim.purpose);
        result.claim = claim.token;
        return result;
    }
    let raw = Zeroizing::new(if len == 0 {
        Vec::new()
    } else {
        // SAFETY: The C ABI caller contract keeps these bytes readable for
        // this synchronous call and the owned copy is zeroized on exit.
        unsafe { std::slice::from_raw_parts(bytes_ptr, len) }.to_vec()
    });
    let frame = normalize_frame(raw.as_slice());
    let action = decide_frame(claim.purpose, &frame);

    let round_scan = {
        let Ok(mut owner) = healthy_lock() else {
            return frame_failure(
                VaultNativeStatus::Internal,
                VAULT_CAMERA_FRAME_ERROR_NATIVE,
                claim.purpose,
            );
        };
        let Some(slot) = owner.scans.camera.slot.as_mut() else {
            return frame_result(VAULT_CAMERA_FRAME_IGNORED, claim.purpose);
        };
        let current_claim = slot.frame_claim.as_ref().is_some_and(|current| {
            current.token == claim.token
                && current.epoch == claim.epoch
                && current.purpose == claim.purpose
                && current.owner_ticket == claim.owner_ticket
        });
        if !current_claim || u64::from(slot.camera_id) != camera {
            return frame_result(VAULT_CAMERA_FRAME_IGNORED, claim.purpose);
        }
        let state = frame_slot_state(slot, camera, consumer_epoch);
        if state != 0 {
            slot.frame_claim = None;
            return frame_result(
                if state == 1 {
                    VAULT_CAMERA_FRAME_PAUSED
                } else {
                    VAULT_CAMERA_FRAME_IGNORED
                },
                claim.purpose,
            );
        }
        if slot.frame_hash == Some(frame.hash) {
            slot.frame_claim = None;
            return frame_result(VAULT_CAMERA_FRAME_DUPLICATE, claim.purpose);
        }
        match action {
            FrameAction::Ignore => {
                slot.frame_claim = None;
                return frame_result(VAULT_CAMERA_FRAME_IGNORED, claim.purpose);
            }
            FrameAction::Fatal(error) => {
                let mut result = frame_failure(VaultNativeStatus::Ok, error, claim.purpose);
                result.claim = claim.token;
                return result;
            }
            FrameAction::Unsupported | FrameAction::Submit => {}
        }
        if claim.purpose == VAULT_CAMERA_PURPOSE_REQUEST_REVIEW {
            let Some(scan) = slot.round_scan.clone() else {
                slot.frame_claim = None;
                return frame_result(VAULT_CAMERA_FRAME_IGNORED, claim.purpose);
            };
            Some(scan)
        } else {
            None
        }
    };

    let (outcome, lifecycle, error_status, unique, expected, consumed) = match claim.purpose {
        VAULT_CAMERA_PURPOSE_UNIFIED => {
            let marker = [0xff_u8];
            let mut value = if action == FrameAction::Unsupported {
                crate::viewing_api::unified_flow::fragment_for_epoch(
                    claim.owner_ticket,
                    &marker,
                    Some(consumer_epoch),
                )
            } else {
                crate::viewing_api::unified_flow::fragment_for_epoch(
                    claim.owner_ticket,
                    frame.bytes.as_slice(),
                    Some(consumer_epoch),
                )
            };
            follow_clocked(&mut value);
            let outcome = if action == FrameAction::Unsupported {
                VAULT_CAMERA_FRAME_UNSUPPORTED
            } else {
                match value.reply {
                    VAULT_CAMERA_FRAME_TERMINAL => VAULT_CAMERA_FRAME_TERMINAL,
                    VAULT_CAMERA_FRAME_PAUSED => VAULT_CAMERA_FRAME_PAUSED,
                    VAULT_CAMERA_FRAME_IGNORED => VAULT_CAMERA_FRAME_IGNORED,
                    _ => VAULT_CAMERA_FRAME_PROGRESS,
                }
            };
            let consumed = value.status == VaultNativeStatus::Ok
                && matches!(
                    outcome,
                    VAULT_CAMERA_FRAME_PROGRESS
                        | VAULT_CAMERA_FRAME_TERMINAL
                        | VAULT_CAMERA_FRAME_UNSUPPORTED
                );
            (outcome, value, VaultNativeStatus::Ok, 0, 0, consumed)
        }
        VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS => {
            let mut value = crate::viewing_api::address_flow::fragment_bytes(
                claim.owner_ticket,
                frame.bytes.as_slice(),
                Some(consumer_epoch),
            );
            follow_clocked(&mut value);
            let outcome = match value.reply {
                VAULT_CAMERA_FRAME_TERMINAL => VAULT_CAMERA_FRAME_TERMINAL,
                VAULT_CAMERA_FRAME_PAUSED => VAULT_CAMERA_FRAME_PAUSED,
                VAULT_CAMERA_FRAME_IGNORED => VAULT_CAMERA_FRAME_IGNORED,
                _ => VAULT_CAMERA_FRAME_PROGRESS,
            };
            let consumed = value.status == VaultNativeStatus::Ok
                && matches!(
                    outcome,
                    VAULT_CAMERA_FRAME_PROGRESS | VAULT_CAMERA_FRAME_TERMINAL
                );
            (outcome, value, VaultNativeStatus::Ok, 0, 0, consumed)
        }
        VAULT_CAMERA_PURPOSE_REQUEST_REVIEW => {
            let scan = round_scan.expect("validated round scan");
            let raw_bytes = frame.bytes.as_slice();
            let is_binary = vault_protocol::is_binary_qr_frame_prefix(raw_bytes);
            if !is_binary && std::str::from_utf8(raw_bytes).is_err() {
                let mut result = frame_failure(
                    VaultNativeStatus::Ok,
                    VAULT_CAMERA_FRAME_ERROR_INVALID_FRAME,
                    claim.purpose,
                );
                result.claim = claim.token;
                return result;
            }
            match crate::round_api::scan_frame_bytes_for_epoch(
                &scan,
                raw_bytes,
                Some(consumer_epoch),
            ) {
                Ok(result) => {
                    let (outcome, unique, expected, consumed) = match result.status {
                        crate::round_api::RoundScanFrameStatus::Refused { reply } => (
                            if reply == VAULT_CAMERA_FRAME_PAUSED {
                                VAULT_CAMERA_FRAME_PAUSED
                            } else {
                                VAULT_CAMERA_FRAME_IGNORED
                            },
                            0,
                            0,
                            false,
                        ),
                        crate::round_api::RoundScanFrameStatus::Incomplete {
                            unique_fragments,
                            expected_fragments,
                        }
                        | crate::round_api::RoundScanFrameStatus::Duplicate {
                            unique_fragments,
                            expected_fragments,
                        } => (
                            VAULT_CAMERA_FRAME_PROGRESS,
                            unique_fragments,
                            expected_fragments,
                            true,
                        ),
                        crate::round_api::RoundScanFrameStatus::RequestReady {
                            unique_fragments,
                            expected_fragments,
                        } => (
                            VAULT_CAMERA_FRAME_TERMINAL,
                            unique_fragments,
                            expected_fragments,
                            true,
                        ),
                    };
                    let mut lifecycle = VaultLifecycleResult::new(0, 0);
                    if outcome == VAULT_CAMERA_FRAME_TERMINAL {
                        if let Ok(mut owner) = healthy_lock() {
                            let _ = close_owned(
                                &mut owner,
                                claim.owner_ticket,
                                consumer_epoch,
                                VaultNativeStatus::Ok,
                            );
                        }
                        follow_clocked(&mut lifecycle);
                    }
                    (
                        outcome,
                        lifecycle,
                        VaultNativeStatus::Ok,
                        unique,
                        expected,
                        consumed,
                    )
                }
                Err(status) => {
                    let mut result = frame_lifecycle_result(
                        VAULT_CAMERA_FRAME_ERROR,
                        claim.purpose,
                        claim.token,
                        VaultLifecycleResult::new(0, 0),
                        status,
                        0,
                        0,
                    );
                    result.status = VaultNativeStatus::Ok as u32;
                    return result;
                }
            }
        }
        _ => {
            let result = frame_result(VAULT_CAMERA_FRAME_IGNORED, claim.purpose);
            if let Ok(mut owner) = healthy_lock()
                && let Some(slot) = owner.scans.camera.slot.as_mut()
                && slot
                    .frame_claim
                    .as_ref()
                    .is_some_and(|current| current.token == claim.token)
            {
                slot.frame_claim = None;
            }
            return result;
        }
    };

    if consumed {
        // Commit the consecutive-duplicate hash only while this exact claim is
        // still live; a terminal flow transition may already have reset it.
        frame_hash_claim(
            camera,
            consumer_epoch,
            claim.purpose,
            claim.token,
            frame.hash,
        );
    }
    frame_lifecycle_result(
        outcome,
        claim.purpose,
        claim.token,
        lifecycle,
        error_status,
        unique,
        expected,
    )
}

/// Read-only rejection on the metadata queue. A miss grants no admission:
/// it must still pass the platform owner and the entire frame path. Never
/// suppress a paused, busy, invalid or stale callback here.
///
/// # Safety
/// A non-null pointer must be readable and unchanged for `len` bytes until return.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_camera_frame_duplicate(
    camera: u64,
    consumer_epoch: u64,
    bytes: *const u8,
    len: usize,
) -> u32 {
    std::panic::catch_unwind(|| {
        if camera == 0
            || consumer_epoch == 0
            || bytes.is_null()
            || len == 0
            || len > vault_protocol::MAX_UR_FRAGMENT_BYTES
        {
            return 0;
        }
        let _entry = crate::network_api::entry();
        // SAFETY: Borrow only for this call under the caller's contract.
        // normalize_frame owns and erases its bounded normalized copy.
        let frame = normalize_frame(unsafe { std::slice::from_raw_parts(bytes, len) });
        let Ok(owner) = healthy_lock() else { return 0 };
        u32::from(owner.scans.camera.slot.as_ref().is_some_and(|slot| {
            frame_slot_state(slot, camera, consumer_epoch) == 0
                && slot.frame_claim.is_none()
                && matches!(decide_frame(slot.purpose, &frame), FrameAction::Submit)
                && slot.frame_hash == Some(frame.hash)
        }))
    })
    .unwrap_or(0)
}

/// One decoded QR frame for the exact live camera id and consumer epoch.
///
/// The return is the complete S8d decision: slot/epoch admission, the explicit
/// outcome (`IGNORED`, `PAUSED`, `BUSY`, `DUPLICATE`, `UNSUPPORTED`, `PROGRESS`,
/// `TERMINAL`, `FATAL`, `ERROR`), byte/charset/frame-size policy, consecutive
/// duplicate/rate suppression, in-flight delivery claim and flow lifecycle
/// fields. Callers treat the reply as authoritative without a live snapshot
/// read. A nonzero `claim` is acknowledged with `vault_camera_frame_delivered`
/// after the native outcome is applied or emitted; until then the next frame is
/// `BUSY`. Every outcome is explicit and fail-closed.
///
/// # Safety
/// `bytes` must be readable and unchanged for `len` bytes during this call.
#[unsafe(no_mangle)]
pub extern "C" fn vault_camera_frame(
    camera: u64,
    consumer_epoch: u64,
    bytes: *const u8,
    len: usize,
) -> VaultCameraFrameResult {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        frame_inner(camera, consumer_epoch, bytes, len)
    }))
    .unwrap_or_else(|_| {
        frame_failure(
            VaultNativeStatus::Internal,
            VAULT_CAMERA_FRAME_ERROR_NATIVE,
            0,
        )
    })
}

/// Acknowledges the exact in-flight frame delivery claim. Stale or foreign
/// claims are ignored; a failed delivery releases the consecutive duplicate
/// hash so the same static QR can be read again.
#[unsafe(no_mangle)]
pub extern "C" fn vault_camera_frame_delivered(camera: u64, claim: u64, delivered: u32) -> u32 {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        if delivered != VAULT_CAMERA_FRAME_DELIVERY_DELIVERED
            && delivered != VAULT_CAMERA_FRAME_DELIVERY_FAILED
        {
            return VaultNativeStatus::InvalidInput as u32;
        }
        let Ok(mut owner) = healthy_lock() else {
            return VaultNativeStatus::Internal as u32;
        };
        let Some(slot) = owner.scans.camera.slot.as_mut() else {
            return VaultNativeStatus::Ok as u32;
        };
        if slot.camera_id == 0
            || u64::from(slot.camera_id) != camera
            || !slot
                .frame_claim
                .as_ref()
                .is_some_and(|current| current.token == claim)
        {
            return VaultNativeStatus::Ok as u32;
        }
        slot.frame_claim = None;
        if delivered == VAULT_CAMERA_FRAME_DELIVERY_FAILED {
            slot.frame_hash = None;
        }
        VaultNativeStatus::Ok as u32
    }))
    .unwrap_or(VaultNativeStatus::Internal as u32)
}
