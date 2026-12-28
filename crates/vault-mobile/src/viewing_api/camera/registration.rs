use super::*;

/// Flow registration before a view exists. Returns `Pending` while another
/// slot owns the process or while the flow already registered.
pub(in crate::viewing_api) fn register(
    owner: &mut ViewingOwner,
    ticket: u64,
    purpose: u32,
) -> Result<(), VaultNativeStatus> {
    if ticket == 0 || !valid_purpose(purpose) {
        return Err(VaultNativeStatus::InvalidInput);
    }
    if owner.lifecycle.session_control.cleanup_faulted() {
        return Err(VaultNativeStatus::Internal);
    }
    if let Some(slot) = owner.scans.camera.slot.as_ref() {
        return if slot.fault == VAULT_CAMERA_FAULT_CLEANUP {
            Err(VaultNativeStatus::Internal)
        } else {
            Err(VaultNativeStatus::Pending)
        };
    }
    owner.scans.camera.slot = Some(Slot::new(ticket, purpose));
    Ok(())
}

/// Registers the currently live signing-round work ticket for a plain round
/// scan when no slot is held yet. The one round owner carries that ticket.
pub(crate) fn register_round_scan(owner: &mut ViewingOwner) -> Result<(), VaultNativeStatus> {
    if owner.scans.camera.slot.is_some() {
        return Ok(());
    }
    use crate::viewing_api::private_work::VAULT_WORK_SIGNING_ROUND;
    let ticket = owner
        .lifecycle
        .private_work
        .tickets()
        .into_iter()
        .find(|ticket| {
            owner.lifecycle.private_work.live(*ticket)
                && owner.lifecycle.private_work.kinds_of(&[*ticket])
                    == 1 << VAULT_WORK_SIGNING_ROUND
        });
    if let Some(ticket) = ticket {
        register(owner, ticket, VAULT_CAMERA_PURPOSE_REQUEST_REVIEW)?;
    }
    Ok(())
}

/// Closes the exact owner ticket and consumer epoch. A former owner or stale
/// epoch is ignored; a registered slot with no view has no native work and
/// finishes inside Rust.
pub(in crate::viewing_api) fn close_owned(
    owner: &mut ViewingOwner,
    ticket: u64,
    epoch: u64,
    refusal: VaultNativeStatus,
) -> bool {
    let Some(slot) = owner.scans.camera.slot.as_ref() else {
        return false;
    };
    if slot.owner_ticket != ticket || slot.consumer_epoch != epoch {
        return false;
    }
    if slot.phase == VAULT_CAMERA_PHASE_REGISTERED {
        owner.scans.camera.slot = None;
        return true;
    }
    owner
        .scans
        .camera
        .slot
        .as_mut()
        .expect("slot")
        .ensure_close(refusal);
    true
}

pub(in crate::viewing_api) fn fence(owner: &mut ViewingOwner, ticket: u64, epoch: u64) -> bool {
    let Some(slot) = owner.scans.camera.slot.as_mut() else {
        return false;
    };
    if slot.owner_ticket != ticket || slot.consumer_epoch != epoch {
        return false;
    }
    slot.fence()
}

pub(in crate::viewing_api) fn handoff(
    owner: &mut ViewingOwner,
    ticket: u64,
    from_epoch: u64,
    selected_purpose: u32,
) -> bool {
    let Some(slot) = owner.scans.camera.slot.as_mut() else {
        return false;
    };
    if slot.owner_ticket != ticket {
        return false;
    }
    slot.handoff(from_epoch, selected_purpose)
}

pub(in crate::viewing_api) fn selection_seen(
    owner: &mut ViewingOwner,
    ticket: u64,
    epoch: u64,
) -> bool {
    let Some(slot) = owner.scans.camera.slot.as_mut() else {
        return false;
    };
    if slot.owner_ticket != ticket {
        return false;
    }
    slot.selection_seen(epoch)
}

/// R8 slot gate shared by both Rust frame intake paths. Acceptance requires
/// the exact owner ticket, purpose, running phase and, when present, consumer
/// epoch; nothing about native effects or a later phase read participates.
pub(in crate::viewing_api) fn frame_admitted(
    owner: &ViewingOwner,
    ticket: u64,
    purpose: u32,
    epoch: Option<u64>,
) -> bool {
    owner
        .scans
        .camera
        .slot
        .as_ref()
        .is_some_and(|slot| slot.frame_admitted(ticket, purpose, epoch))
}

/// Explicit frame reply for the flow intake entries. A paused exact slot
/// answers PAUSED; any other non-admitted call is IGNORED. The caller promotes
/// an admitted frame to TERMINAL when it consumed a terminal candidate.
pub(in crate::viewing_api) fn frame_reply(
    owner: &ViewingOwner,
    ticket: u64,
    purpose: u32,
    epoch: Option<u64>,
    terminal: bool,
) -> u32 {
    if let Some(slot) = owner.scans.camera.slot.as_ref()
        && slot.live()
        && slot.owner_ticket == ticket
        && slot.purpose == purpose
        && slot.fault == VAULT_CAMERA_FAULT_NONE
        && !slot.close_pending
        && slot.phase == VAULT_CAMERA_PHASE_PAUSED
    {
        return VAULT_CAMERA_FRAME_PAUSED;
    }
    if frame_admitted(owner, ticket, purpose, epoch) {
        if terminal {
            VAULT_CAMERA_FRAME_TERMINAL
        } else {
            VAULT_CAMERA_FRAME_PROGRESS
        }
    } else {
        VAULT_CAMERA_FRAME_IGNORED
    }
}

/// Explicit frame reply for the round intake entry. The bound round scan is
/// the exact capture identity; a paused exact slot answers PAUSED.
pub(crate) fn scan_frame_reply(
    owner: &ViewingOwner,
    scan: &RoundScanHandle,
    epoch: Option<u64>,
    terminal: bool,
) -> u32 {
    let Some(slot) = owner
        .scans
        .camera
        .slot
        .as_ref()
        .filter(|slot| slot.round_scan.as_ref() == Some(scan))
    else {
        return VAULT_CAMERA_FRAME_IGNORED;
    };
    if slot.live()
        && slot.purpose == VAULT_CAMERA_PURPOSE_REQUEST_REVIEW
        && slot.fault == VAULT_CAMERA_FAULT_NONE
        && !slot.close_pending
        && slot.phase == VAULT_CAMERA_PHASE_PAUSED
    {
        return VAULT_CAMERA_FRAME_PAUSED;
    }
    if slot.frame_admitted(
        slot.owner_ticket,
        VAULT_CAMERA_PURPOSE_REQUEST_REVIEW,
        epoch,
    ) {
        if terminal {
            VAULT_CAMERA_FRAME_TERMINAL
        } else {
            VAULT_CAMERA_FRAME_PROGRESS
        }
    } else {
        VAULT_CAMERA_FRAME_IGNORED
    }
}

/// Test fixture: a standalone round scan runs against a real streaming slot.
#[cfg(test)]
pub(in crate::viewing_api) fn install_test_round_camera(
    owner: &mut ViewingOwner,
    scan: RoundScanHandle,
) -> u64 {
    if let Some(slot) = owner.scans.camera.slot.as_mut()
        && slot.purpose == VAULT_CAMERA_PURPOSE_REQUEST_REVIEW
        && slot.live()
        && slot.fault == VAULT_CAMERA_FAULT_NONE
        && !slot.close_pending
    {
        slot.round_scan = Some(scan);
        return u64::from(slot.camera_id);
    }
    if owner.scans.camera.slot.is_some() {
        return 0;
    }
    let next = owner
        .scans
        .camera
        .next_camera_id
        .checked_add(1)
        .unwrap_or(1);
    owner.scans.camera.next_camera_id = next;
    let mut slot = Slot::new(0, VAULT_CAMERA_PURPOSE_REQUEST_REVIEW);
    slot.camera_id = next;
    slot.view_id = Some(7);
    slot.phase = VAULT_CAMERA_PHASE_STREAMING;
    slot.consumer_epoch = 1;
    slot.opened = true;
    slot.streamed = true;
    slot.revision = 1;
    slot.round_scan = Some(scan);
    owner.scans.camera.slot = Some(slot);
    u64::from(next)
}

/// Test fixture: ensures a standalone round scan has a bound streaming slot.
#[cfg(test)]
pub(crate) fn ensure_test_round_camera(owner: &mut ViewingOwner, scan: RoundScanHandle) -> u64 {
    if owner
        .scans
        .camera
        .slot
        .as_ref()
        .is_some_and(|slot| slot.round_scan.as_ref() == Some(&scan))
    {
        return owner
            .scans
            .camera
            .slot
            .as_ref()
            .map_or(0, |slot| u64::from(slot.camera_id));
    }
    install_test_round_camera(owner, scan)
}

/// Test fixture: promotes the flow's registered slot to a streaming capture.
#[cfg(test)]
pub(crate) fn test_start_flow_camera(ticket: u64, purpose: u32) -> u64 {
    let Ok(mut owner) = crate::viewing_api::owner().lock() else {
        return 0;
    };
    let Some(slot) = owner.scans.camera.slot.as_ref() else {
        return 0;
    };
    if slot.owner_ticket != ticket || slot.purpose != purpose {
        return 0;
    }
    if slot.camera_id == 0 {
        let next = owner
            .scans
            .camera
            .next_camera_id
            .checked_add(1)
            .unwrap_or(1);
        owner.scans.camera.next_camera_id = next;
        if let Some(slot) = owner.scans.camera.slot.as_mut() {
            slot.camera_id = next;
        }
    }
    let slot = owner
        .scans
        .camera
        .slot
        .as_mut()
        .expect("validated test flow camera");
    slot.view_id = Some(7);
    slot.phase = VAULT_CAMERA_PHASE_STREAMING;
    slot.actions = 0;
    slot.refusal = VaultNativeStatus::Ok;
    slot.fault = VAULT_CAMERA_FAULT_NONE;
    slot.consumer_epoch = slot.consumer_epoch.max(1);
    slot.start_deadline = 0;
    slot.close_pending = false;
    slot.close_wait = false;
    slot.close_step = 0;
    slot.closed = false;
    slot.hidden = false;
    slot.opened = true;
    slot.streamed = true;
    slot.first_frame_issued = true;
    slot.run_acked = true;
    slot.paused_from = None;
    slot.rebound = false;
    slot.selection_pending = false;
    slot.resend = false;
    slot.start_refused = false;
    slot.reset_frame();
    slot.revision = slot.revision.max(1);
    u64::from(slot.camera_id)
}

/// Test fixture: makes a unified-adopted round scan's bound slot active for
/// standalone round intake tests.
#[cfg(test)]
pub(crate) fn test_activate_round_camera(ticket: u64) -> bool {
    let Ok(mut owner) = crate::viewing_api::owner().lock() else {
        return false;
    };
    let Some(slot) = owner.scans.camera.slot.as_mut() else {
        return false;
    };
    if slot.owner_ticket != ticket || slot.round_scan.is_none() {
        return false;
    }
    slot.purpose = VAULT_CAMERA_PURPOSE_REQUEST_REVIEW;
    slot.phase = VAULT_CAMERA_PHASE_ACTIVE;
    slot.actions = 0;
    slot.fault = VAULT_CAMERA_FAULT_NONE;
    slot.close_pending = false;
    slot.opened = true;
    slot.streamed = true;
    slot.consumer_epoch = slot.consumer_epoch.max(1);
    slot.reset_frame();
    true
}

/// Test fixture: drops any standalone round fixture camera before a unified
/// flow test starts its own real flow slot.
#[cfg(test)]
pub(crate) fn test_clear_round_fixture_camera() {
    let Ok(mut owner) = crate::viewing_api::owner().lock() else {
        return;
    };
    if owner.scans.camera.slot.as_ref().is_some_and(|slot| {
        slot.purpose == VAULT_CAMERA_PURPOSE_REQUEST_REVIEW && slot.owner_ticket == 0
    }) {
        owner.scans.camera.slot = None;
    }
}

/// Test fixture: drops a standalone round fixture slot for this scan.
#[cfg(test)]
pub(crate) fn test_finish_round_camera(scan: &RoundScanHandle) {
    let Ok(mut owner) = crate::viewing_api::owner().lock() else {
        return;
    };
    if owner
        .scans
        .camera
        .slot
        .as_ref()
        .is_some_and(|slot| slot.round_scan.as_ref() == Some(scan))
    {
        owner.scans.camera.slot = None;
    }
}

/// Test fixture: drops the flow's fixture camera slot after its test ends.
#[cfg(test)]
pub(crate) fn test_finish_flow_camera(ticket: u64) {
    let Ok(mut owner) = crate::viewing_api::owner().lock() else {
        return;
    };
    if owner
        .scans
        .camera
        .slot
        .as_ref()
        .is_some_and(|slot| slot.owner_ticket == ticket)
    {
        owner.scans.camera.slot = None;
    }
}

/// Test fixture: sends one physical camera event to the current capture.
#[cfg(test)]
pub(crate) fn test_camera_event(event: u32, facts: u32) -> VaultLifecycleResult {
    let camera = vault_camera_snapshot(0).ticket;
    crate::vault_lifecycle_event(event, 2, facts, camera)
}

/// Current consumer epoch of a live slot owned by `ticket`.
pub(in crate::viewing_api) fn epoch(owner: &ViewingOwner, ticket: u64) -> Option<u64> {
    owner
        .scans
        .camera
        .slot
        .as_ref()
        .filter(|slot| {
            slot.owner_ticket == ticket
                && (slot.live() || slot.phase == VAULT_CAMERA_PHASE_REGISTERED)
        })
        .map(|slot| slot.consumer_epoch)
}

/// Releases the unbound slot a flow registered before its view existed.
pub(in crate::viewing_api) fn drop_registered(owner: &mut ViewingOwner, ticket: u64) {
    if owner.scans.camera.slot.as_ref().is_some_and(|slot| {
        slot.phase == VAULT_CAMERA_PHASE_REGISTERED && slot.owner_ticket == ticket
    }) {
        owner.scans.camera.slot = None;
    }
}

/// Binds the round scan created on a unified flow ticket to its camera slot.
pub(crate) fn bind_round_scan(
    owner: &mut ViewingOwner,
    ticket: u64,
    scan: RoundScanHandle,
) -> bool {
    let Some(slot) = owner.scans.camera.slot.as_mut() else {
        return false;
    };
    if !slot.live()
        || slot.owner_ticket != ticket
        || slot.fault != VAULT_CAMERA_FAULT_NONE
        || slot.close_pending
        || slot.round_scan.is_some()
    {
        return false;
    }
    slot.round_scan = Some(scan);
    true
}

/// Binds a plain round scan to its already registered request-review slot.
pub(crate) fn bind_round_scan_to_waiting_slot(
    owner: &mut ViewingOwner,
    scan: RoundScanHandle,
) -> bool {
    let Some(slot) = owner.scans.camera.slot.as_mut() else {
        return false;
    };
    if !(slot.live() || slot.phase == VAULT_CAMERA_PHASE_REGISTERED)
        || slot.purpose != VAULT_CAMERA_PURPOSE_REQUEST_REVIEW
        || slot.fault != VAULT_CAMERA_FAULT_NONE
        || slot.close_pending
        || slot.round_scan.is_some()
        || !owner.lifecycle.private_work.live(slot.owner_ticket)
    {
        return false;
    }
    slot.round_scan = Some(scan);
    true
}

/// A JNI delivery failure repeats the pending camera effect on the next event.
#[cfg(any(test, target_os = "android"))]
pub(in crate::viewing_api) fn undelivered(owner: &mut ViewingOwner) {
    if let Some(slot) = owner.scans.camera.slot.as_mut()
        && slot.camera_id != 0
    {
        slot.resend = true;
    }
}

/// Marks a result from an unhealthy owner fail-closed for any camera this
/// process still holds.
pub(super) fn mark_unhealthy(result: &mut VaultLifecycleResult) {
    result.status = VaultNativeStatus::Internal;
    result.effects |= LIFECYCLE_EFFECT_CAMERA_CLOSE;
}

/// Follow entries must leave an unhealthy result untouched when no slot is
/// held: today's apps only understand bit 17 as closing an existing camera.
pub(in crate::viewing_api) fn mark_unhealthy_if_slot(result: &mut VaultLifecycleResult) {
    if crate::viewing_api::cleanup_lock()
        .scans
        .camera
        .slot
        .is_some()
    {
        mark_unhealthy(result);
    }
}

/// Merges pending camera effects and the camera's wake into a result produced
/// by another entry while the viewing owner is locked.
pub(super) fn augment_locked(
    owner: &mut ViewingOwner,
    now_ms: u64,
    result: &mut VaultLifecycleResult,
) {
    let effects = owner.scans.camera.pending_effects();
    result.merge_scan(effects);
    if effects != 0 || owner.scans.camera.has_wait() {
        let existing = result.wake_ms;
        crate::viewing_api::lifecycle::wait(owner, now_ms, result);
        if existing != 0 && (result.wake_ms == 0 || existing < result.wake_ms) {
            result.wake_ms = existing;
        }
    }
}

/// One camera event through the shared lifecycle entry.
pub(in crate::viewing_api) fn event_locked(
    owner: Option<&mut ViewingOwner>,
    post: &mut crate::viewing_api::lifecycle::PostLockActions,
    event_num: u32,
    now_ms: u64,
    facts: u32,
    arg: u64,
) -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult::new(0, 0);
    let Some(owner) = owner else {
        mark_unhealthy(&mut result);
        return result;
    };
    let previous_fault = owner.scans.camera.slot.as_ref().map(|slot| slot.fault);
    let capture = owner.scans.camera.slot.as_ref().and_then(|slot| {
        (slot.live() && slot.camera_id != 0 && u64::from(slot.camera_id) == arg)
            .then(|| (slot.owner_ticket, slot.round_scan.clone()))
    });
    result.status = owner.scans.camera.handle(event_num, now_ms, facts, arg);
    let mut deferred: Option<RoundRetirement> = None;
    let mut extra_effects = 0;
    if event_num == LIFECYCLE_CAMERA_CAPTURE_CLOSED
        && result.status == VaultNativeStatus::Ok
        && let Some((ticket, scan)) = capture
    {
        extra_effects |= crate::viewing_api::unified_flow::capture_closed_locked(owner, ticket);
        if let Some(scan) = scan {
            let (_stopped, retirement) = crate::round_api::camera_stopped_locked(owner, &scan);
            deferred = retirement;
        }
    }
    let latched = owner.scans.camera.slot.as_ref().and_then(|slot| {
        (slot.fault == VAULT_CAMERA_FAULT_CLEANUP
            && previous_fault != Some(VAULT_CAMERA_FAULT_CLEANUP))
        .then(|| work_fault_mask(slot.purpose))
    });
    if let Some(mask) = latched {
        owner.lifecycle.session_control.report_work_fault(mask);
    }
    result.merge_scan(owner.scans.camera.pending_effects() | extra_effects);
    if latched.is_some() {
        result.effects |= LIFECYCLE_EFFECT_COVER | LIFECYCLE_EFFECT_RETIRE;
    }
    if owner.scans.camera.has_wait() {
        crate::viewing_api::lifecycle::wait(owner, now_ms, &mut result);
    }
    post.round = deferred;
    result
}

/// Runs last after every ordinary lifecycle result and every other direct
/// entry, adding pending camera effects and wait so none is lost.
pub(in crate::viewing_api) fn follow_locked(
    owner: &mut crate::viewing_api::ViewingOwner,
    now_ms: u64,
    result: &mut VaultLifecycleResult,
) {
    augment_locked(owner, now_ms, result);
}

/// Same as [`follow`] for direct entries that carry no native clock.
pub(in crate::viewing_api) fn follow_clocked(result: &mut VaultLifecycleResult) {
    let Ok(mut owner) = healthy_lock() else {
        mark_unhealthy_if_slot(result);
        return;
    };
    let now_ms = owner.scans.round.now_ms();
    augment_locked(&mut owner, now_ms, result);
}

/// Reads the current slot when `camera` is zero, otherwise that exact camera id.
#[unsafe(no_mangle)]
pub extern "C" fn vault_camera_snapshot(camera: u64) -> VaultCameraSnapshot {
    crate::ffi_guard(
        || {
            let Ok(owner) = healthy_lock() else {
                return VaultCameraSnapshot::default();
            };
            owner.scans.camera.snapshot(camera)
        },
        VaultCameraSnapshot::default,
    )
}

/// Reserves the view for a registered flow by work ticket and view id. The
/// returned `ticket` is the camera id.
#[unsafe(no_mangle)]
pub extern "C" fn vault_camera_reserve(
    ticket: u64,
    view_id: i64,
    now_ms: u64,
    facts: u32,
) -> VaultLifecycleResult {
    crate::ffi_guard(
        || {
            let mut result = VaultLifecycleResult::new(0, 0);
            if ticket == 0
                || facts & !KNOWN_FACTS != 0
                || crate::round_api::validate_now_ms(now_ms).is_err()
            {
                result.status = VaultNativeStatus::InvalidInput;
                return result;
            }
            if crate::ensure_custody_healthy().is_err() {
                mark_unhealthy(&mut result);
                return result;
            }
            let Ok(mut owner) = owner().lock() else {
                mark_unhealthy(&mut result);
                return result;
            };
            let now_ms = owner.observe_clock(now_ms);
            let admission =
                crate::viewing_api::admission::decide(&owner, VAULT_ADMIT_CAMERA, facts);
            if admission != VAULT_ADMISSION_OK {
                result.reply = match admission {
                    VAULT_ADMISSION_STORAGE => LIFECYCLE_REPLY_STORAGE,
                    VAULT_ADMISSION_INACTIVE => LIFECYCLE_REPLY_INTERRUPTED,
                    _ => LIFECYCLE_REPLY_BUSY,
                };
            } else if !owner.lifecycle.private_work.live(ticket) {
                result.status = VaultNativeStatus::InvalidHandle;
            } else {
                result = owner.scans.camera.reserve_registered(ticket, view_id);
            }
            augment_locked(&mut owner, now_ms, &mut result);
            result
        },
        || VaultLifecycleResult::fail_closed(crate::VaultNativeStatus::Internal),
    )
}
