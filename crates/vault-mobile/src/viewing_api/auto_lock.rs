//! Process Auto-lock presence and deadline.
//!
//! Native reports OS lifecycle events with its sleep-inclusive monotonic
//! millisecond clock. This owner never reads `Instant`, which stops while the
//! phone sleeps. Native coalesces duplicate OS callbacks, keeps the preference
//! file, schedules the single timer it is given, and enters its existing Lock
//! path whenever a result says `lock`. Repeated lock answers while a device
//! stays unsafe are expected; native keeps the request fence until its Lock
//! drains.

use super::*;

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
    /// One: enter the existing native Lock path now.
    pub lock: u32,
    /// One: an actual-background epoch is current.
    pub background: u32,
    /// One: this event began a new background epoch.
    pub entered: u32,
    /// Echo with `AUTO_LOCK_TIMER` when the scheduled timer fires.
    pub timer_epoch: u64,
    /// Zero: no timer. Otherwise schedule one recheck after this many ms.
    pub timer_ms: u64,
}

impl VaultAutoLockResult {
    /// Every consumer reads a failure as lock, background and a new epoch.
    pub(crate) fn fail_closed(status: VaultNativeStatus) -> Self {
        Self {
            status,
            lock: 1,
            background: 1,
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
    lock: bool,
    background: bool,
    entered: bool,
    timer: Option<(u64, u64)>,
}

impl From<AutoLockDecision> for VaultAutoLockResult {
    fn from(value: AutoLockDecision) -> Self {
        let (timer_epoch, timer_ms) = value.timer.unwrap_or((0, 0));
        Self {
            status: VaultNativeStatus::Ok,
            lock: value.lock.into(),
            background: value.background.into(),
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
}

impl AutoLock {
    fn apply(&mut self, event: AutoLockEvent, now_ms: u64, device_safe: bool) -> AutoLockDecision {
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
        if lock {
            self.consume_deadline();
        }
        let timer = if reschedule && !lock {
            self.deadline()
                .map(|deadline| (self.epoch, deadline.saturating_sub(now_ms)))
        } else {
            None
        };
        AutoLockDecision {
            lock,
            background: self.is_background(),
            entered,
            timer,
        }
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
                let decision = owner.auto_lock.apply(event, now_ms, device_safe);
                match event {
                    AutoLockEvent::Active
                        if !decision.lock && !owner.session_control.lock_pending() =>
                    {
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
                if decision.lock {
                    // Publish the session fence in the same viewing critical section
                    // as expiry. Native delivery and the drain may run much later.
                    owner.session_control.fence();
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
