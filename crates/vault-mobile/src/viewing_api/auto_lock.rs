//! Process Auto-lock presence and deadline.
//!
//! Native reports OS lifecycle events with its sleep-inclusive monotonic
//! millisecond clock. This owner never reads `Instant`, which stops while the
//! phone sleeps. Native coalesces duplicate OS callbacks, keeps the preference
//! file and schedules the single timer it is given. A decision to lock installs
//! the session fence here, in the same critical section. `lock` then asks native
//! to start its Lock path once for that fence, and `admitted` stays zero until
//! the Lock drains and a safe foreground check follows.

use std::sync::atomic::{AtomicBool, Ordering};

use super::*;

/// A failed report cannot reach the owner's request state. Native still starts
/// its Lock path only once until a report succeeds again.
static FAILED_REPORT_LOCK: AtomicBool = AtomicBool::new(false);

pub const AUTO_LOCK_ACTIVE: u32 = 1;
pub const AUTO_LOCK_INACTIVE: u32 = 2;
pub const AUTO_LOCK_BACKGROUND: u32 = 3;
pub const AUTO_LOCK_LOCK_NOW: u32 = 4;
pub const AUTO_LOCK_TIMER: u32 = 5;
pub const AUTO_LOCK_ADMISSION: u32 = 6;

#[repr(C)]
#[derive(Debug, PartialEq, Eq)]
pub struct VaultAutoLockResult {
    pub status: VaultNativeStatus,
    /// One: this event requested a Lock. Start the native Lock path once.
    pub lock: u32,
    /// One: Auto-lock admits protected work in this foreground.
    pub admitted: u32,
    /// One: this event began a new background epoch.
    pub entered: u32,
    /// Echo with `AUTO_LOCK_TIMER` when the scheduled timer fires.
    pub timer_epoch: u64,
    /// Zero: no timer. Otherwise schedule one recheck after this many ms.
    pub timer_ms: u64,
}

impl VaultAutoLockResult {
    /// A failure admits nothing, requests one Lock and begins a new epoch.
    pub(crate) fn fail_closed(status: VaultNativeStatus) -> Self {
        Self {
            status,
            lock: (!FAILED_REPORT_LOCK.swap(true, Ordering::SeqCst)).into(),
            admitted: 0,
            entered: 1,
            timer_epoch: 0,
            timer_ms: 0,
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
enum Presence {
    #[default]
    Foreground,
    Inactive,
    /// `None` after expiry or an immediate lock consumed the deadline.
    Background {
        deadline_ms: Option<u64>,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum AutoLockEvent {
    Active,
    Inactive,
    /// `None` when the preference is unreadable or outside 0, 30 and 60.
    Background {
        delay_seconds: Option<u64>,
    },
    LockNow,
    Timer {
        epoch: u64,
    },
    Admission,
}

impl AutoLockEvent {
    fn decode(event: u32, delay_seconds: u32, timer_epoch: u64) -> Option<Self> {
        Some(match event {
            AUTO_LOCK_ACTIVE => Self::Active,
            AUTO_LOCK_INACTIVE => Self::Inactive,
            AUTO_LOCK_BACKGROUND => Self::Background {
                delay_seconds: matches!(delay_seconds, 0 | 30 | 60).then_some(delay_seconds.into()),
            },
            AUTO_LOCK_LOCK_NOW => Self::LockNow,
            AUTO_LOCK_TIMER => Self::Timer { epoch: timer_epoch },
            AUTO_LOCK_ADMISSION => Self::Admission,
            _ => return None,
        })
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
struct AutoLockDecision {
    /// The session must be locked, whether or not a Lock already runs.
    lock: bool,
    /// This decision needs a new session fence and one native Lock.
    request: bool,
    admitted: bool,
    background: bool,
    entered: bool,
    timer: Option<(u64, u64)>,
}

impl From<AutoLockDecision> for VaultAutoLockResult {
    fn from(value: AutoLockDecision) -> Self {
        let (timer_epoch, timer_ms) = value.timer.unwrap_or((0, 0));
        Self {
            status: VaultNativeStatus::Ok,
            lock: value.request.into(),
            admitted: value.admitted.into(),
            entered: value.entered.into(),
            timer_epoch,
            timer_ms,
        }
    }
}

/// A fresh process has no deadline; restart begins locked in the wallet owner.
#[derive(Default)]
pub(super) struct AutoLock {
    presence: Presence,
    /// Advances whenever a scheduled timer becomes stale.
    epoch: u64,
    /// Auto-lock asked for a Lock and has admitted nothing since.
    requested: bool,
}

impl AutoLock {
    /// `lock_pending` is the session fence before this event.
    fn apply(
        &mut self,
        event: AutoLockEvent,
        now_ms: u64,
        device_safe: bool,
        lock_pending: bool,
    ) -> AutoLockDecision {
        let mut entered = false;
        let mut reschedule = false;
        let lock = match event {
            AutoLockEvent::Active => {
                let lock = !device_safe || self.expired(now_ms);
                // A completed drain may reactivate registration only for a safe return.
                self.presence = if device_safe {
                    Presence::Foreground
                } else {
                    Presence::Inactive
                };
                self.epoch = self.epoch.wrapping_add(1);
                lock
            }
            AutoLockEvent::Inactive => {
                // Temporary inactivity never starts or cancels grace.
                if self.presence == Presence::Foreground {
                    self.presence = Presence::Inactive;
                }
                false
            }
            AutoLockEvent::Background { delay_seconds } => {
                if self.is_background() {
                    // Duplicate callbacks share the first captured epoch.
                    false
                } else if self.requested {
                    // Nothing was admitted after the requested Lock, so this
                    // background has no session to keep through a grace period.
                    entered = true;
                    self.presence = Presence::Background { deadline_ms: None };
                    false
                } else {
                    entered = true;
                    reschedule = true;
                    self.epoch = self.epoch.wrapping_add(1);
                    let deadline_ms = delay_seconds
                        .and_then(|seconds| seconds.checked_mul(1_000))
                        .and_then(|delay| now_ms.checked_add(delay));
                    self.presence = Presence::Background { deadline_ms };
                    deadline_ms.is_none() || !device_safe || self.expired(now_ms)
                }
            }
            AutoLockEvent::LockNow => true,
            AutoLockEvent::Timer { epoch } => {
                if epoch != self.epoch || self.deadline().is_none() {
                    // A stale callback can neither lock nor reschedule.
                    false
                } else {
                    reschedule = true;
                    !device_safe || self.expired(now_ms)
                }
            }
            AutoLockEvent::Admission => !device_safe || self.expired(now_ms),
        };
        // One Lock covers every check until the next admission. An explicit
        // LockNow always locks, and an actual return to an unsafe device asks
        // again because Android resumes from that Lock's completion.
        let request = lock
            && !lock_pending
            && (!self.requested || matches!(event, AutoLockEvent::LockNow | AutoLockEvent::Active));
        if lock {
            self.consume_deadline();
            self.requested = true;
        } else if !lock_pending
            && !self.is_background()
            && matches!(event, AutoLockEvent::Active | AutoLockEvent::Admission)
        {
            self.requested = false;
        }
        let timer = if reschedule && !lock {
            self.deadline()
                .map(|deadline| (self.epoch, deadline.saturating_sub(now_ms)))
        } else {
            None
        };
        AutoLockDecision {
            lock,
            request,
            admitted: self.admitted(),
            background: self.is_background(),
            entered,
            timer,
        }
    }

    /// Auto-lock admits protected work in this foreground.
    pub(super) fn admitted(&self) -> bool {
        !self.requested && !self.is_background()
    }

    pub(super) fn is_foreground(&self) -> bool {
        self.presence == Presence::Foreground
    }

    fn is_background(&self) -> bool {
        matches!(self.presence, Presence::Background { .. })
    }

    fn deadline(&self) -> Option<u64> {
        match self.presence {
            Presence::Background { deadline_ms } => deadline_ms,
            Presence::Foreground | Presence::Inactive => None,
        }
    }

    /// The deadline is inclusive: reaching it exactly expires grace.
    fn expired(&self, now_ms: u64) -> bool {
        self.deadline().is_some_and(|deadline| now_ms >= deadline)
    }

    fn consume_deadline(&mut self) {
        if self.is_background() {
            self.presence = Presence::Background { deadline_ms: None };
        }
        self.epoch = self.epoch.wrapping_add(1);
    }
}

/// Reports one lifecycle event. `now_ms` is the native sleep-inclusive
/// monotonic clock; `device_safe` is one unless the OS reports the device
/// locked or unavailable; `delay_seconds` is read only for background, where
/// any value other than 0, 30 or 60 means the preference is unreadable;
/// `timer_epoch` is read only for a timer callback.
#[unsafe(no_mangle)]
pub extern "C" fn vault_auto_lock_event(
    event: u32,
    now_ms: u64,
    device_safe: u32,
    delay_seconds: u32,
    timer_epoch: u64,
) -> VaultAutoLockResult {
    let Some(event) = AutoLockEvent::decode(event, delay_seconds, timer_epoch) else {
        return VaultAutoLockResult::fail_closed(VaultNativeStatus::InvalidInput);
    };
    let device_safe = match device_safe {
        0 => false,
        1 => true,
        _ => return VaultAutoLockResult::fail_closed(VaultNativeStatus::InvalidInput),
    };
    catch_unwind(|| {
        if crate::ensure_custody_healthy().is_err() {
            return VaultAutoLockResult::fail_closed(VaultNativeStatus::Internal);
        }
        match owner().lock() {
            Ok(mut owner) => {
                FAILED_REPORT_LOCK.store(false, Ordering::SeqCst);
                let lock_pending = owner.session_control.lock_pending();
                let decision = owner
                    .auto_lock
                    .apply(event, now_ms, device_safe, lock_pending);
                match event {
                    AutoLockEvent::Active if !decision.lock && !lock_pending => {
                        owner.private_work.active()
                    }
                    AutoLockEvent::Inactive => owner.private_work.inactive(),
                    AutoLockEvent::Background { .. } => {
                        let keep_display = !decision.lock
                            && decision.background
                            && !owner.session_control.admission_blocked()
                            && crate::round_api::can_retain_display(&owner);
                        owner.private_work.background(keep_display);
                    }
                    _ => {}
                }
                if decision.request {
                    // Publish the session fence in the same viewing critical section
                    // as expiry. Native delivery and the drain may run much later.
                    owner.session_control.fence();
                }
                if decision.lock {
                    owner
                        .private_work
                        .retire_all(private_work::VAULT_WORK_RETIRE_LOCK);
                }
                decision.into()
            }
            Err(_) => VaultAutoLockResult::fail_closed(VaultNativeStatus::Internal),
        }
    })
    .unwrap_or_else(|_| VaultAutoLockResult::fail_closed(VaultNativeStatus::Internal))
}

#[cfg(test)]
mod tests;
