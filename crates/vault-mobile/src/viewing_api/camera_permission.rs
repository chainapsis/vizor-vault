//! Camera permission state machine: OS prompt, arm handshake, foreground return
//! and storage exclusion. Native queries authorization status, runs the OS
//! request and observes lifecycle facts; this module decides every answer.

use super::{
    address_flow::LIFECYCLE_EFFECTS_DONE, admission::*, auto_lock::AutoLockEvent, lifecycle::*, *,
};

/// Native asks to check or request camera permission. `arg` is the OS status
/// [`VAULT_CAMERA_OS_NOT_DETERMINED`]..[`VAULT_CAMERA_OS_AUTHORIZED`].
pub const LIFECYCLE_PERMISSION_REQUEST: u32 = 41;
/// The Dart arm handshake was accepted. `arg` is the permission ticket.
pub const LIFECYCLE_PERMISSION_ARMED: u32 = 42;
/// The OS prompt returned granted. `arg` is the permission ticket.
pub const LIFECYCLE_PERMISSION_GRANTED: u32 = 43;
/// The OS prompt returned denied. `arg` is the permission ticket.
pub const LIFECYCLE_PERMISSION_DENIED: u32 = 44;
/// Native could not arm or launch the prompt. `arg` is the permission ticket.
pub const LIFECYCLE_PERMISSION_FAILED: u32 = 45;
/// Android's `onUserLeaveHint` fact. Returns `USER_LEAVE_CONSUMED` when the
/// first expected hint belongs to the pending prompt; otherwise it revokes it.
pub const LIFECYCLE_USER_LEAVE: u32 = 46;

/// Read the permission snapshot and run its current arm, prompt or completion
/// step. Ack with `EFFECTS_DONE` carrying the snapshot ticket.
pub const SCAN_SIGNAL_PERMISSION_CHANGED: u32 = 1 << 22;

/// Native maps these to its own authorization status. Unknown values fail input.
pub const VAULT_CAMERA_OS_NOT_DETERMINED: u64 = 1;
pub const VAULT_CAMERA_OS_DENIED: u64 = 2;
pub const VAULT_CAMERA_OS_RESTRICTED: u64 = 3;
pub const VAULT_CAMERA_OS_AUTHORIZED: u64 = 4;

pub const VAULT_PERMISSION_PHASE_NONE: u32 = 0;
/// Native sends `cameraPermissionTicketArmed` and awaits the Dart ack.
pub const VAULT_PERMISSION_PHASE_ARM: u32 = 1;
/// Native invokes the OS request with `request_code`.
pub const VAULT_PERMISSION_PHASE_PROMPT: u32 = 2;
/// Native completes its pending reply with `outcome`; ack clears the request.
pub const VAULT_PERMISSION_PHASE_COMPLETE: u32 = 3;
/// Native already replied inactive and keeps exclusion until the OS callback.
pub const VAULT_PERMISSION_PHASE_REVOKED: u32 = 4;

const PERMISSION_ARM_WINDOW_MS: u64 = 5_000;
const REQUEST_CODE_START: u32 = 0x5e00;
const REQUEST_CODE_END: u32 = 0xffff;
/// Permission tickets are separate from work and camera ids.
const TICKET_BASE: u64 = 1 << 32;
/// The permission ack marker sits above work tickets (below 2^63), with the
/// acknowledged snapshot phase in bits 60..62.
const ACK_MARKER: u64 = 1 << 63;
const ACK_SHIFT: u32 = 60;
const ACK_PHASE_MASK: u64 = 0x7 << ACK_SHIFT;
const TICKET_LIMIT: u64 = 1 << ACK_SHIFT;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Platform {
    Android,
    Ios,
}

/// The platform rule lives in Rust: iOS never uses the Android arm handshake.
fn default_platform() -> Platform {
    if cfg!(target_os = "ios") {
        Platform::Ios
    } else {
        Platform::Android
    }
}

pub(super) fn is_effect_ack(arg: u64) -> bool {
    arg & ACK_MARKER != 0
}

#[cfg(test)]
pub(super) fn ack_arg(ticket: u64, phase: u32) -> u64 {
    ACK_MARKER | (u64::from(phase & 0x7) << ACK_SHIFT) | ticket
}

#[repr(C)]
#[derive(Debug, PartialEq, Eq)]
pub struct VaultPermissionSnapshot {
    pub ticket: u64,
    pub phase: u32,
    pub request_code: u32,
    pub outcome: u32,
}

fn zero_snapshot() -> VaultPermissionSnapshot {
    VaultPermissionSnapshot {
        ticket: 0,
        phase: VAULT_PERMISSION_PHASE_NONE,
        request_code: 0,
        outcome: 0,
    }
}

struct PermissionRequest {
    ticket: u64,
    request_code: u32,
    platform: Platform,
    phase: u32,
    outcome: u32,
    /// Inclusive deadline for the Android arm handshake, leave hint and prompt.
    deadline: u64,
    clear_on_ack: bool,
    saw_inactive: bool,
    returned_to_foreground: bool,
    os_outcome: Option<u32>,
    user_leave_consumed: bool,
}

pub(super) struct CameraPermission {
    current: Option<PermissionRequest>,
    next_ticket: u64,
    next_request_code: u32,
    effect_pending: bool,
    effect_ticket: u64,
    effect_phase: u32,
    platform: Platform,
}

impl Default for CameraPermission {
    fn default() -> Self {
        Self {
            current: None,
            next_ticket: 0,
            next_request_code: 0,
            effect_pending: false,
            effect_ticket: 0,
            effect_phase: 0,
            platform: default_platform(),
        }
    }
}

impl CameraPermission {
    /// A pending prompt or unresolved reply excludes new storage work.
    pub(super) fn busy(&self) -> bool {
        self.current.is_some()
    }

    /// A transient OS inactivity can belong to an armed or launched prompt.
    /// A revoked prompt awaiting its late OS callback only keeps exclusion.
    pub(super) fn pending(&self) -> bool {
        self.current.as_ref().is_some_and(|request| {
            matches!(
                request.phase,
                VAULT_PERMISSION_PHASE_ARM | VAULT_PERMISSION_PHASE_PROMPT
            )
        })
    }

    pub(super) fn wake(&self, now_ms: u64) -> Option<u64> {
        let request = self.current.as_ref()?;
        if request.platform != Platform::Android {
            return None;
        }
        let waiting = request.phase == VAULT_PERMISSION_PHASE_ARM
            || request.phase == VAULT_PERMISSION_PHASE_PROMPT && !request.saw_inactive;
        waiting.then(|| request.deadline.saturating_sub(now_ms).max(1))
    }

    pub(super) fn has_pending_effect(&self) -> bool {
        self.effect_pending
    }

    fn require_effect(&mut self, ticket: u64) {
        self.effect_pending = true;
        self.effect_ticket = ticket;
        self.effect_phase = self
            .current
            .as_ref()
            .filter(|request| request.ticket == ticket)
            .map_or(0, |request| request.phase);
    }

    pub(super) fn snapshot(&self, ticket: u64) -> VaultPermissionSnapshot {
        if ticket != 0
            && !self
                .current
                .as_ref()
                .is_some_and(|request| request.ticket == ticket)
        {
            return zero_snapshot();
        }
        self.current
            .as_ref()
            .map_or_else(zero_snapshot, |request| VaultPermissionSnapshot {
                ticket: request.ticket,
                phase: request.phase,
                request_code: request.request_code,
                outcome: request.outcome,
            })
    }

    fn next_ticket_and_code(&mut self) -> Option<(u64, u32)> {
        let base = self.next_ticket.max(TICKET_BASE);
        let ticket = base
            .checked_add(1)
            .filter(|ticket| *ticket < TICKET_LIMIT)?;
        let code = if self.next_request_code == 0 {
            REQUEST_CODE_START
        } else if self.next_request_code > REQUEST_CODE_END {
            return None;
        } else {
            self.next_request_code
        };
        self.next_ticket = ticket;
        self.next_request_code = code.saturating_add(1);
        Some((ticket, code))
    }

    /// Any actual background, Lock or destroyed screen ends a pending prompt.
    /// A launched OS prompt keeps exclusion until its callback arrives.
    pub(super) fn revoke(&mut self, outcome: u32) -> bool {
        let Some(request) = self.current.as_mut() else {
            return false;
        };
        if matches!(
            request.phase,
            VAULT_PERMISSION_PHASE_COMPLETE | VAULT_PERMISSION_PHASE_REVOKED
        ) {
            return false;
        }
        let callback_outstanding =
            request.phase == VAULT_PERMISSION_PHASE_PROMPT && request.os_outcome.is_none();
        let ticket = request.ticket;
        request.outcome = outcome;
        request.clear_on_ack = !callback_outstanding;
        request.deadline = 0;
        request.os_outcome = None;
        request.phase = if callback_outstanding {
            VAULT_PERMISSION_PHASE_REVOKED
        } else {
            VAULT_PERMISSION_PHASE_COMPLETE
        };
        self.require_effect(ticket);
        true
    }

    fn complete(&mut self, ticket: u64, outcome: u32) -> bool {
        let Some(request) = self
            .current
            .as_mut()
            .filter(|request| request.ticket == ticket)
        else {
            return false;
        };
        if request.phase == VAULT_PERMISSION_PHASE_REVOKED {
            return false;
        }
        request.outcome = outcome;
        request.phase = VAULT_PERMISSION_PHASE_COMPLETE;
        request.clear_on_ack = true;
        request.deadline = 0;
        self.require_effect(ticket);
        true
    }

    fn resolve_if_ready(&mut self) -> bool {
        let Some(request) = self.current.as_ref() else {
            return false;
        };
        if request.phase != VAULT_PERMISSION_PHASE_PROMPT || !request.returned_to_foreground {
            return false;
        }
        let Some(outcome) = request.os_outcome else {
            return false;
        };
        let ticket = request.ticket;
        self.complete(ticket, outcome)
    }

    fn expire_due(&mut self, now_ms: u64) -> bool {
        let Some(request) = self.current.as_ref() else {
            return false;
        };
        if request.platform != Platform::Android {
            return false;
        }
        let expired = match request.phase {
            VAULT_PERMISSION_PHASE_ARM => now_ms >= request.deadline,
            VAULT_PERMISSION_PHASE_PROMPT => {
                !request.saw_inactive && request.os_outcome.is_none() && now_ms >= request.deadline
            }
            _ => false,
        };
        if !expired {
            return false;
        }
        let ticket = request.ticket;
        self.complete(ticket, LIFECYCLE_REPLY_PERMISSION_UNAVAILABLE)
    }

    /// Observe the one lifecycle state. The result is read for effects after
    /// this call, so a prompt-caused inactivity keeps its request alive.
    pub(super) fn observe(&mut self, event: AutoLockEvent, now_ms: u64, lock: bool) {
        match event {
            AutoLockEvent::Active => {
                if let Some(request) = self.current.as_mut()
                    && !lock
                    && request.phase == VAULT_PERMISSION_PHASE_PROMPT
                    && request.saw_inactive
                {
                    request.returned_to_foreground = true;
                }
                if !lock {
                    let _ = self.resolve_if_ready();
                }
            }
            AutoLockEvent::Inactive => {
                if lock {
                    let _ = self.revoke(LIFECYCLE_REPLY_INTERRUPTED);
                } else {
                    let expire = if let Some(request) = self.current.as_mut()
                        && request.phase == VAULT_PERMISSION_PHASE_PROMPT
                    {
                        match request.platform {
                            Platform::Ios => {
                                request.saw_inactive = true;
                                request.returned_to_foreground = false;
                                false
                            }
                            Platform::Android if request.saw_inactive => {
                                request.returned_to_foreground = false;
                                false
                            }
                            Platform::Android if now_ms < request.deadline => {
                                request.saw_inactive = true;
                                request.returned_to_foreground = false;
                                false
                            }
                            Platform::Android => true,
                        }
                    } else {
                        false
                    };
                    if expire {
                        let _ = self.expire_due(now_ms);
                    }
                }
            }
            AutoLockEvent::Background | AutoLockEvent::LockNow => {
                let _ = self.revoke(LIFECYCLE_REPLY_INTERRUPTED);
            }
            AutoLockEvent::Wake => {
                let _ = self.expire_due(now_ms);
            }
            AutoLockEvent::Admission => {}
        }
    }

    fn armed(&mut self, now_ms: u64, ticket: u64) -> VaultLifecycleResult {
        let mut result = VaultLifecycleResult::new(0, 0);
        let Some(request) = self
            .current
            .as_mut()
            .filter(|request| request.ticket == ticket)
        else {
            result.status = VaultNativeStatus::InvalidHandle;
            return result;
        };
        if request.phase == VAULT_PERMISSION_PHASE_ARM {
            if now_ms < request.deadline {
                request.phase = VAULT_PERMISSION_PHASE_PROMPT;
                self.require_effect(ticket);
            } else {
                self.complete(ticket, LIFECYCLE_REPLY_PERMISSION_UNAVAILABLE);
            }
        }
        result
    }

    fn os_result(&mut self, now_ms: u64, ticket: u64, outcome: u32) -> VaultLifecycleResult {
        let mut result = VaultLifecycleResult::new(0, 0);
        let Some(request) = self
            .current
            .as_mut()
            .filter(|request| request.ticket == ticket)
        else {
            result.status = VaultNativeStatus::InvalidHandle;
            return result;
        };
        if request.platform == Platform::Android
            && request.phase == VAULT_PERMISSION_PHASE_PROMPT
            && !request.saw_inactive
            && now_ms >= request.deadline
        {
            self.complete(ticket, LIFECYCLE_REPLY_PERMISSION_UNAVAILABLE);
            return result;
        }
        match request.phase {
            // iOS waits for the first-use foreground return in either order.
            // Android defers only while the prompt itself paused the Activity.
            VAULT_PERMISSION_PHASE_PROMPT => {
                if request.os_outcome.is_some() {
                    return result;
                }
                request.os_outcome = Some(outcome);
                let ready = match request.platform {
                    Platform::Android => !request.saw_inactive || request.returned_to_foreground,
                    Platform::Ios => request.returned_to_foreground,
                };
                if ready {
                    self.complete(ticket, outcome);
                }
            }
            // Background already answered inactive. The late callback only
            // ends the storage exclusion; a lost completion ack still clears.
            VAULT_PERMISSION_PHASE_REVOKED => {
                if self.effect_pending && self.effect_ticket == ticket {
                    if let Some(request) = self.current.as_mut() {
                        request.phase = VAULT_PERMISSION_PHASE_COMPLETE;
                        request.clear_on_ack = true;
                    }
                } else {
                    self.current = None;
                }
            }
            VAULT_PERMISSION_PHASE_COMPLETE => {}
            _ => result.status = VaultNativeStatus::Pending,
        }
        result
    }

    fn failed(&mut self, ticket: u64) -> VaultLifecycleResult {
        let mut result = VaultLifecycleResult::new(0, 0);
        let Some(request) = self
            .current
            .as_ref()
            .filter(|request| request.ticket == ticket)
        else {
            result.status = VaultNativeStatus::InvalidHandle;
            return result;
        };
        match request.phase {
            VAULT_PERMISSION_PHASE_ARM | VAULT_PERMISSION_PHASE_PROMPT => {
                self.complete(ticket, LIFECYCLE_REPLY_PERMISSION_UNAVAILABLE);
            }
            VAULT_PERMISSION_PHASE_REVOKED => {
                if self.effect_pending && self.effect_ticket == ticket {
                    if let Some(request) = self.current.as_mut() {
                        request.phase = VAULT_PERMISSION_PHASE_COMPLETE;
                        request.clear_on_ack = true;
                    }
                } else {
                    self.current = None;
                }
            }
            _ => {}
        }
        result
    }

    fn user_leave(&mut self, now_ms: u64, result: &mut VaultLifecycleResult) {
        let Some(request) = self.current.as_mut() else {
            return;
        };
        let expected = request.platform == Platform::Android
            && request.phase == VAULT_PERMISSION_PHASE_PROMPT
            && !request.user_leave_consumed
            && !request.saw_inactive
            && now_ms < request.deadline;
        if expected {
            request.user_leave_consumed = true;
            result.flags |= LIFECYCLE_FLAG_USER_LEAVE_CONSUMED;
        } else {
            let _ = self.revoke(LIFECYCLE_REPLY_INTERRUPTED);
        }
    }

    fn effects_done(&mut self, ticket: u64, phase: u32) -> VaultLifecycleResult {
        let mut result = VaultLifecycleResult::new(0, 0);
        if self.effect_pending && self.effect_ticket == ticket && self.effect_phase == phase {
            self.effect_pending = false;
            self.effect_ticket = 0;
            self.effect_phase = 0;
            if self.current.as_ref().is_some_and(|request| {
                request.ticket == ticket
                    && request.phase == VAULT_PERMISSION_PHASE_COMPLETE
                    && request.clear_on_ack
            }) {
                self.current = None;
            }
        } else if self.effect_pending && self.effect_ticket != ticket {
            result.status = VaultNativeStatus::InvalidHandle;
        }
        result
    }
}

fn request(
    owner: &mut ViewingOwner,
    now_ms: u64,
    facts: u32,
    os_status: u64,
) -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult::new(0, 0);
    let admission = decide_start(owner, facts);
    if admission == VAULT_ADMISSION_INACTIVE {
        result.reply = LIFECYCLE_REPLY_INTERRUPTED;
        return result;
    }
    if os_status == VAULT_CAMERA_OS_AUTHORIZED {
        result.reply = LIFECYCLE_REPLY_PERMISSION_GRANTED;
        return result;
    }
    match admission {
        VAULT_ADMISSION_STORAGE => result.reply = LIFECYCLE_REPLY_PERMISSION_UNAVAILABLE,
        VAULT_ADMISSION_BUSY => result.reply = LIFECYCLE_REPLY_BUSY,
        _ => match os_status {
            VAULT_CAMERA_OS_DENIED | VAULT_CAMERA_OS_RESTRICTED => {
                result.reply = LIFECYCLE_REPLY_PERMISSION_DENIED;
            }
            VAULT_CAMERA_OS_NOT_DETERMINED => {
                if let Some((ticket, request_code)) =
                    owner.scans.camera_permission.next_ticket_and_code()
                {
                    let platform = owner.scans.camera_permission.platform;
                    let (phase, deadline) = match platform {
                        Platform::Android => (
                            VAULT_PERMISSION_PHASE_ARM,
                            now_ms.saturating_add(PERMISSION_ARM_WINDOW_MS),
                        ),
                        Platform::Ios => (VAULT_PERMISSION_PHASE_PROMPT, 0),
                    };
                    owner.scans.camera_permission.current = Some(PermissionRequest {
                        ticket,
                        request_code,
                        platform,
                        phase,
                        outcome: 0,
                        deadline,
                        clear_on_ack: false,
                        saw_inactive: false,
                        returned_to_foreground: false,
                        os_outcome: None,
                        user_leave_consumed: false,
                    });
                    owner.scans.camera_permission.require_effect(ticket);
                } else {
                    result.reply = LIFECYCLE_REPLY_PERMISSION_UNAVAILABLE;
                }
            }
            _ => result.status = VaultNativeStatus::InvalidInput,
        },
    }
    result
}

pub(super) fn event_locked(
    owner: Option<&mut ViewingOwner>,
    event: u32,
    now_ms: u64,
    facts: u32,
    arg: u64,
) -> VaultLifecycleResult {
    if event == LIFECYCLE_PERMISSION_REQUEST
        && !matches!(
            arg,
            VAULT_CAMERA_OS_NOT_DETERMINED
                | VAULT_CAMERA_OS_DENIED
                | VAULT_CAMERA_OS_RESTRICTED
                | VAULT_CAMERA_OS_AUTHORIZED
        )
    {
        let mut result = VaultLifecycleResult::new(0, 0);
        result.status = VaultNativeStatus::InvalidInput;
        return result;
    }
    let Some(owner) = owner else {
        let mut result = VaultLifecycleResult::new(0, 0);
        result.status = VaultNativeStatus::Internal;
        if event == LIFECYCLE_PERMISSION_REQUEST {
            result.reply = LIFECYCLE_REPLY_PERMISSION_UNAVAILABLE;
        }
        return result;
    };
    let mut result =
        match event {
            LIFECYCLE_PERMISSION_REQUEST => request(owner, now_ms, facts, arg),
            LIFECYCLE_PERMISSION_ARMED => owner.scans.camera_permission.armed(now_ms, arg),
            LIFECYCLE_PERMISSION_GRANTED => owner.scans.camera_permission.os_result(
                now_ms,
                arg,
                LIFECYCLE_REPLY_PERMISSION_GRANTED,
            ),
            LIFECYCLE_PERMISSION_DENIED => owner.scans.camera_permission.os_result(
                now_ms,
                arg,
                LIFECYCLE_REPLY_PERMISSION_DENIED,
            ),
            LIFECYCLE_PERMISSION_FAILED => owner.scans.camera_permission.failed(arg),
            LIFECYCLE_USER_LEAVE => {
                let mut value = VaultLifecycleResult::new(0, 0);
                owner.scans.camera_permission.user_leave(now_ms, &mut value);
                value
            }
            LIFECYCLE_EFFECTS_DONE => {
                let phase = ((arg & ACK_PHASE_MASK) >> ACK_SHIFT) as u32;
                if phase == 0 {
                    let mut value = VaultLifecycleResult::new(0, 0);
                    value.status = VaultNativeStatus::InvalidInput;
                    value
                } else {
                    owner
                        .scans
                        .camera_permission
                        .effects_done(arg & (TICKET_LIMIT - 1), phase)
                }
            }
            _ => {
                let mut value = VaultLifecycleResult::new(0, 0);
                value.status = VaultNativeStatus::InvalidInput;
                value
            }
        };
    if event != LIFECYCLE_EFFECTS_DONE && owner.scans.camera_permission.has_pending_effect() {
        result.merge_scan(SCAN_SIGNAL_PERMISSION_CHANGED);
    }
    super::lifecycle::wait(owner, now_ms, &mut result);
    result
}

#[cfg(test)]
pub(super) fn event(event: u32, now_ms: u64, facts: u32, arg: u64) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();

    let mut owner = healthy_lock().ok();
    event_locked(owner.as_deref_mut(), event, now_ms, facts, arg)
}

/// Runs after every ordinary lifecycle result. STOP revokes a pending prompt;
/// an unacknowledged PERMISSION_CHANGED is repeated on the next result.
pub(super) fn follow_locked(
    owner: &mut crate::viewing_api::ViewingOwner,
    event: u32,
    result: &mut VaultLifecycleResult,
) {
    if result.effects & LIFECYCLE_EFFECT_STOP != 0 {
        let _ = owner
            .scans
            .camera_permission
            .revoke(LIFECYCLE_REPLY_INTERRUPTED);
    }
    if event != LIFECYCLE_EFFECTS_DONE && owner.scans.camera_permission.has_pending_effect() {
        result.merge_scan(SCAN_SIGNAL_PERMISSION_CHANGED);
    }
}

/// Reads the current permission snapshot, or one exact ticket when nonzero.
#[unsafe(no_mangle)]
pub extern "C" fn vault_permission_snapshot(ticket: u64) -> VaultPermissionSnapshot {
    crate::ffi_guard(
        || {
            let Ok(owner) = healthy_lock() else {
                return zero_snapshot();
            };
            owner.scans.camera_permission.snapshot(ticket)
        },
        zero_snapshot,
    )
}

#[cfg(test)]
mod tests;
