//! Process Auto-lock presence and deadline.
//!
//! [`lifecycle`](super::lifecycle) feeds this machine OS lifecycle events with
//! the native sleep-inclusive monotonic millisecond clock. It never reads
//! `Instant`, which stops while the phone sleeps. A decision to lock installs
//! the session fence in the same critical section, and `admitted` stays false
//! until that Lock drains and a safe foreground check follows.

/// The delays a user can choose.
pub(crate) const AUTO_LOCK_DELAYS_SECONDS: [u64; 3] = [0, 30, 60];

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
pub(crate) enum AutoLockEvent {
    Active,
    Inactive,
    Background,
    LockNow,
    /// The grace deadline may have passed.
    Wake,
    Admission,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(super) struct AutoLockDecision {
    /// The session must be locked, whether or not a Lock already runs.
    pub(super) lock: bool,
    /// This decision needs a new session fence and one Lock.
    pub(super) request: bool,
    pub(super) admitted: bool,
    pub(super) background: bool,
    /// This event began a new background epoch.
    pub(super) entered: bool,
}

/// A fresh process has no deadline; restart begins locked in the wallet owner.
#[derive(Default)]
pub(super) struct AutoLock {
    presence: Presence,
    /// Auto-lock asked for a Lock and has admitted nothing since.
    requested: bool,
    /// Stored delay; zero until policy storage reads a valid record or fails
    /// closed to immediate locking.
    delay_seconds: u64,
}

impl AutoLock {
    pub(super) fn set_delay_seconds(&mut self, delay: u64) {
        self.delay_seconds = if AUTO_LOCK_DELAYS_SECONDS.contains(&delay) {
            delay
        } else {
            0
        };
    }

    /// `lock_pending` is the session fence before this event.
    pub(super) fn apply(
        &mut self,
        event: AutoLockEvent,
        now_ms: u64,
        device_safe: bool,
        lock_pending: bool,
    ) -> AutoLockDecision {
        let mut entered = false;
        let lock = match event {
            AutoLockEvent::Active => {
                let lock = !device_safe || self.expired(now_ms);
                // A completed drain may reactivate registration only for a safe return.
                self.presence = if device_safe {
                    Presence::Foreground
                } else {
                    Presence::Inactive
                };
                lock
            }
            AutoLockEvent::Inactive => {
                // Temporary inactivity never starts or cancels grace. The screen
                // turning off also arrives as inactivity, and it locks.
                if self.presence == Presence::Foreground {
                    self.presence = Presence::Inactive;
                }
                !device_safe
            }
            AutoLockEvent::Background => {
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
                    let deadline_ms = self
                        .delay_seconds
                        .checked_mul(1_000)
                        .and_then(|delay| now_ms.checked_add(delay));
                    self.presence = Presence::Background { deadline_ms };
                    deadline_ms.is_none() || !device_safe || self.expired(now_ms)
                }
            }
            AutoLockEvent::LockNow => true,
            // Native also wakes for other work. Without a deadline there is
            // nothing to decide, and before it this only looks again later.
            AutoLockEvent::Wake => {
                self.deadline().is_some() && (!device_safe || self.expired(now_ms))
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
        AutoLockDecision {
            lock,
            request,
            admitted: self.admitted(),
            background: self.is_background(),
            entered,
        }
    }

    /// Auto-lock admits protected work in this foreground.
    pub(super) fn admitted(&self) -> bool {
        !self.requested && !self.is_background()
    }

    pub(super) fn is_foreground(&self) -> bool {
        self.presence == Presence::Foreground
    }

    pub(super) fn is_background(&self) -> bool {
        matches!(self.presence, Presence::Background { .. })
    }

    #[cfg(test)]
    pub(super) fn delay_seconds_for_test(&self) -> u64 {
        self.delay_seconds
    }

    /// What is left of the grace period, if one runs.
    pub(super) fn grace_ms(&self, now_ms: u64) -> Option<u64> {
        self.deadline()
            .map(|deadline| deadline.saturating_sub(now_ms).max(1))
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
    }
}

#[cfg(test)]
mod tests;
